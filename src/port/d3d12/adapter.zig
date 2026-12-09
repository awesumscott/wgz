//! D3D12's half of an adapter (`docs/design/d3d12-backend.md`, "Device, adapters and surfaces"): what the port reads from a DXGI
//! adapter and a device made on it (`Description`), whether it can run there (feature level 11_0, shader model 6.0, resource
//! binding tier 2), and the neutral answers the core works with. Everything but `describe` is a pure function of a `Description`,
//! so the tests need no D3D12. The adapter keeps no DXGI object: `Device.open` finds it again by its LUID (or as WARP).
const std = @import("std");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const adapter_mod = @import("../adapter.zig");
const format = @import("../format.zig");
const shader = @import("../shader.zig");
const d3d_instance = @import("instance.zig");
const d3d_surface = @import("surface.zig");
const d3d_format = @import("format.zig");
const d3d_buffer = @import("buffer.zig");
const surface = @import("../surface.zig");

const dc = d3d.c;
const FeatureSet = adapter_mod.FeatureSet;
const Limits = adapter_mod.Limits;

/// The lowest shader model and resource binding tier the port runs on (feature level 11_0 is what the device is made at).
pub const min_shader_model = dc.D3D_SHADER_MODEL_6_0;
pub const min_binding_tier = dc.D3D12_RESOURCE_BINDING_TIER_2;

/// Everything the port reads from an adapter. Real adapters fill it with `describe`; tests build it by hand.
pub const Description = struct {
    name_buf: [256]u8 = @splat(0),
    name_len: usize = 0,
    vendor_id: u32 = 0,
    device_id: u32 = 0,
    /// The adapter's LUID, by which `Device.open` finds it again.
    luid: dc.LUID = .{},
    /// WARP, the software rasteriser (`DXGI_ADAPTER_FLAG_SOFTWARE`).
    software: bool = false,
    /// Bytes of video memory not shared with the CPU.
    dedicated_video_memory: u64 = 0,
    /// Bytes of system memory the adapter may use (`DXGI_ADAPTER_DESC1.SharedSystemMemory`).
    shared_system_memory: u64 = 8 << 30,
    /// The address bits one resource may span (`MaxGPUVirtualAddressBitsPerResource`), which bound a buffer.
    va_bits_per_resource: u32 = 40,
    /// The user-mode driver's version (`CheckInterfaceSupport`), as text; empty when the adapter does not say.
    driver_buf: [32]u8 = @splat(0),
    driver_len: usize = 0,
    /// Whether a device could be made at feature level 11_0; the rest is read from it, and stays zero without one.
    device: bool = true,
    feature_level: dc.D3D_FEATURE_LEVEL = dc.D3D_FEATURE_LEVEL_12_1,
    shader_model: dc.D3D_SHADER_MODEL = dc.D3D_SHADER_MODEL_6_7,
    binding_tier: dc.D3D12_RESOURCE_BINDING_TIER = dc.D3D12_RESOURCE_BINDING_TIER_3,
    heap_tier: dc.D3D12_RESOURCE_HEAP_TIER = dc.D3D12_RESOURCE_HEAP_TIER_2,
    /// Whether shaders run 16-bit operations natively (`D3D12_OPTIONS4.Native16BitShaderOpsSupported`), which shader model 6.2's
    /// `half` needs.
    native_16bit: bool = true,
    /// Whether shaders may use wave operations (`D3D12_OPTIONS1.WaveOps`), which WGSL's subgroup functions are.
    wave_ops: bool = true,
    /// The smallest and the largest wave (`D3D12_OPTIONS1.WaveLaneCountMin` and `WaveLaneCountMax`), a subgroup's sizes.
    wave_lane_min: u32 = 4,
    wave_lane_max: u32 = 32,
    /// Whether shaders may use 64-bit integer operations (`D3D12_OPTIONS1.Int64ShaderOps`), `shader_int64`'s.
    int64_ops: bool = true,
    /// Whether shaders may do atomics on 64-bit integers in group-shared memory (`D3D12_OPTIONS9.AtomicInt64OnGroupSharedSupported`);
    /// on raw buffers shader model 6.6 has them on every device. `shader_int64_atomics` needs both.
    atomic_int64_group_shared: bool = true,
    /// Memory shared with the CPU (an integrated GPU, or WARP).
    uma: bool = false,
    /// Ticks per second of the direct queue's timestamps; 0 when it has none.
    timestamp_frequency: u64 = 10_000_000,
    /// What the device offers of each format (`d3d12/format.zig`, `formatsOf`).
    formats: format.Formats = .none,

    /// The adapter's name.
    pub fn name(self: *const Description) []const u8 {
        return self.name_buf[0..self.name_len];
    }

    /// The driver version, or empty.
    pub fn driver(self: *const Description) []const u8 {
        return self.driver_buf[0..self.driver_len];
    }

    /// Sets the name of a hand-built description.
    pub fn setName(self: *Description, text: []const u8) void {
        self.name_len = @min(text.len, self.name_buf.len);
        @memcpy(self.name_buf[0..self.name_len], text[0..self.name_len]);
    }

    /// Sets the driver version from `CheckInterfaceSupport`'s 64 bits (four 16-bit parts, most significant first).
    pub fn setDriverVersion(self: *Description, v: u64) void {
        const parts = [4]u64{ v >> 48, (v >> 32) & 0xffff, (v >> 16) & 0xffff, v & 0xffff };
        self.driver_len = (std.fmt.bufPrint(&self.driver_buf, "{d}.{d}.{d}.{d}", .{ parts[0], parts[1], parts[2], parts[3] }) catch unreachable).len;
    }
};

/// Reads `a`, and a device made on it at feature level 11_0 through `entry` (released again), into a description. An adapter that
/// makes no device is described with `device` false.
pub fn describe(entry: *const d3d.Entry, a: *dc.IDXGIAdapter1) d3d.Error!Description {
    var raw: dc.DXGI_ADAPTER_DESC1 = .{};
    try d3d.call(a, "GetDesc1", .{&raw});
    var d: Description = .{
        .vendor_id = raw.VendorId,
        .device_id = raw.DeviceId,
        .luid = raw.AdapterLuid,
        .software = raw.Flags & dc.DXGI_ADAPTER_FLAG_SOFTWARE != 0,
        .dedicated_video_memory = raw.DedicatedVideoMemory,
        .shared_system_memory = raw.SharedSystemMemory,
        .device = false,
        .feature_level = 0,
        .shader_model = 0,
        .binding_tier = 0,
        .heap_tier = 0,
        .native_16bit = false,
        .wave_ops = false,
        .wave_lane_min = 0,
        .wave_lane_max = 0,
        .int64_ops = false,
        .atomic_int64_group_shared = false,
        .timestamp_frequency = 0,
    };
    d.name_len = d3d.utf8Of(&d.name_buf, &raw.Description).len;
    var version: dc.LARGE_INTEGER = .{ .QuadPart = 0 };
    if (d3d.invoke(a, "CheckInterfaceSupport", .{ &d3d.iid.IDXGIDevice, &version }) >= 0) d.setDriverVersion(@bitCast(version.QuadPart));

    var raw_device: ?*anyopaque = null;
    if (entry.createDevice(@ptrCast(a), dc.D3D_FEATURE_LEVEL_11_0, &d3d.iid.ID3D12Device, &raw_device) < 0) return d;
    const device: *dc.ID3D12Device = @ptrCast(@alignCast(raw_device.?));
    defer d3d.release(device);
    d.device = true;
    readDevice(&d, device);
    return d;
}

/// `CheckFeatureSupport` of `data` (a pointer to the feature's struct) for `feature`.
fn feature(device: *dc.ID3D12Device, f: dc.D3D12_FEATURE, data: anytype) bool {
    return d3d.invoke(device, "CheckFeatureSupport", .{ f, @as(?*anyopaque, @ptrCast(data)), @as(dc.UINT, @sizeOf(@TypeOf(data.*))) }) >= 0;
}

/// `d3d12/format.zig`'s question about a format, put to a device.
const FormatQuery = struct {
    device: *dc.ID3D12Device,

    /// What the device supports of `f`, or null when it does not know the format.
    pub fn support(self: FormatQuery, f: d3d_format.Dxgi) ?d3d_format.Support {
        var data: dc.D3D12_FEATURE_DATA_FORMAT_SUPPORT = .{ .Format = f };
        if (!feature(self.device, dc.D3D12_FEATURE_FORMAT_SUPPORT, &data)) return null;
        return .{ .s1 = data.Support1, .s2 = data.Support2 };
    }
};

/// Fills the capabilities of `d` from `device`.
fn readDevice(d: *Description, device: *dc.ID3D12Device) void {
    const levels = [_]dc.D3D_FEATURE_LEVEL{ dc.D3D_FEATURE_LEVEL_11_0, dc.D3D_FEATURE_LEVEL_11_1, dc.D3D_FEATURE_LEVEL_12_0, dc.D3D_FEATURE_LEVEL_12_1, dc.D3D_FEATURE_LEVEL_12_2 };
    var fl: dc.D3D12_FEATURE_DATA_FEATURE_LEVELS = .{ .NumFeatureLevels = levels.len, .pFeatureLevelsRequested = &levels };
    d.feature_level = if (feature(device, dc.D3D12_FEATURE_FEATURE_LEVELS, &fl)) fl.MaxSupportedFeatureLevel else dc.D3D_FEATURE_LEVEL_11_0;

    // A runtime refuses to be asked about a shader model newer than it knows, so the question goes down from the newest the
    // headers name until one is answered.
    var sm: dc.D3D12_FEATURE_DATA_SHADER_MODEL = .{};
    var ask: dc.D3D_SHADER_MODEL = dc.D3D_HIGHEST_SHADER_MODEL;
    d.shader_model = dc.D3D_SHADER_MODEL_5_1;
    while (ask >= dc.D3D_SHADER_MODEL_6_0) : (ask -= 1) {
        sm.HighestShaderModel = ask;
        if (feature(device, dc.D3D12_FEATURE_SHADER_MODEL, &sm)) {
            d.shader_model = sm.HighestShaderModel;
            break;
        }
    }

    var options: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS = .{};
    if (feature(device, dc.D3D12_FEATURE_D3D12_OPTIONS, &options)) {
        d.binding_tier = options.ResourceBindingTier;
        d.heap_tier = options.ResourceHeapTier;
    }
    var options4: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS4 = .{};
    if (feature(device, dc.D3D12_FEATURE_D3D12_OPTIONS4, &options4)) d.native_16bit = options4.Native16BitShaderOpsSupported != 0;
    var options1: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS1 = .{};
    if (feature(device, dc.D3D12_FEATURE_D3D12_OPTIONS1, &options1)) {
        d.wave_ops = options1.WaveOps != 0;
        d.wave_lane_min = options1.WaveLaneCountMin;
        d.wave_lane_max = options1.WaveLaneCountMax;
        d.int64_ops = options1.Int64ShaderOps != 0;
    }
    var options9: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS9 = .{};
    if (feature(device, dc.D3D12_FEATURE_D3D12_OPTIONS9, &options9)) d.atomic_int64_group_shared = options9.AtomicInt64OnGroupSharedSupported != 0;
    var arch: dc.D3D12_FEATURE_DATA_ARCHITECTURE1 = .{};
    if (feature(device, dc.D3D12_FEATURE_ARCHITECTURE1, &arch)) d.uma = arch.UMA != 0;
    // 31 bits is the least D3D12 gives a resource, at feature level 11_0.
    var va: dc.D3D12_FEATURE_DATA_GPU_VIRTUAL_ADDRESS_SUPPORT = .{};
    d.va_bits_per_resource = if (feature(device, dc.D3D12_FEATURE_GPU_VIRTUAL_ADDRESS_SUPPORT, &va)) va.MaxGPUVirtualAddressBitsPerResource else 31;
    d.formats = d3d_format.formatsOf(FormatQuery{ .device = device });

    const desc: dc.D3D12_COMMAND_QUEUE_DESC = .{ .Type = dc.D3D12_COMMAND_LIST_TYPE_DIRECT };
    var raw_queue: ?*anyopaque = null;
    if (d3d.invoke(device, "CreateCommandQueue", .{ &desc, &d3d.iid.ID3D12CommandQueue, &raw_queue }) < 0) return;
    const queue: *dc.ID3D12CommandQueue = @ptrCast(@alignCast(raw_queue.?));
    defer d3d.release(queue);
    var frequency: u64 = 0;
    if (d3d.invoke(queue, "GetTimestampFrequency", .{&frequency}) >= 0) d.timestamp_frequency = frequency;
}

// ---------------------------------------------------------------- what the core asks

/// Whether the port can run on `d`: a device at feature level 11_0, shader model 6.0 and resource binding tier 2, and WebGPU's
/// default limits (see `adapter.shortfall`). An adapter below that is refused, never reported with lower limits.
pub fn accepts(d: *const Description) bool {
    return meetsRequirements(d) and adapter_mod.shortfall(&limitsFor(d)) == null;
}

/// Everything `accepts` asks except the limits.
pub fn meetsRequirements(d: *const Description) bool {
    return d.device and d.shader_model >= min_shader_model and d.binding_tier >= min_binding_tier;
}

/// Whether `d` runs the shaders of a module that uses `f16`: shader model 6.2 and native 16-bit shader operations.
pub fn shaderF16Supported(d: *const Description) bool {
    return d.shader_model >= dc.D3D_SHADER_MODEL_6_2 and d.native_16bit;
}

/// Whether `d` runs the shaders of a module that uses 64-bit atomics: 64-bit integer operations, shader model 6.6 (which the
/// emitter writes such an entry point in and which has the atomics on raw buffers everywhere) and, for group-shared memory, the
/// optional `AtomicInt64OnGroupSharedSupported`.
pub fn shaderInt64AtomicsSupported(d: *const Description) bool {
    return d.int64_ops and d.shader_model >= dc.D3D_SHADER_MODEL_6_6 and d.atomic_int64_group_shared;
}

/// The neutral kind of an adapter: WARP is a CPU, a GPU that shares the CPU's memory integrated, any other discrete.
pub fn deviceType(d: *const Description) adapter_mod.DeviceType {
    if (d.software) return .cpu;
    return if (d.uma) .integrated else .discrete;
}

/// The largest buffer `d` makes: a resource spans at most `va_bits_per_resource` bits of address, less the 64 KiB a heap of its
/// own rounds up to (measured on WARP, which spans 32 bits: 4 GiB - 64 KiB is made, 4 GiB - 256 B is out of memory), and no more
/// than the adapter's memory, dedicated and shared.
pub fn maxBufferSize(d: *const Description) u64 {
    const span = (@as(u64, 1) << @intCast(@min(d.va_bits_per_resource, 63))) - d3d_buffer.placement;
    return @min(span, d.dedicated_video_memory + d.shared_system_memory);
}

/// The limits `d` offers: WebGPU's defaults, raised to what D3D12 fixes for every device the port accepts, and the buffer sizes
/// to `maxBufferSize`. A storage binding is a raw view, whose size `arrayLength` reads as a 32-bit count of bytes, so it binds
/// at most 4 GiB - 4 (measured: the debug layer takes raw views of up to 4 GiB - 64 KiB on the Arc and WARP). The binding
/// counts, which follow the binding tier, keep the defaults.
pub fn limitsFor(d: *const Description) Limits {
    var l = adapter_mod.defaultLimits();
    const buffer = maxBufferSize(d);
    adapter_mod.setLimit(&l, "maxBufferSize", buffer);
    adapter_mod.setLimit(&l, "maxStorageBufferBindingSize", @min(buffer, (4 << 30) - 4));
    const set = adapter_mod.setLimit;
    set(&l, "maxTextureDimension1D", dc.D3D12_REQ_TEXTURE1D_U_DIMENSION);
    set(&l, "maxTextureDimension2D", dc.D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION);
    set(&l, "maxTextureDimension3D", dc.D3D12_REQ_TEXTURE3D_U_V_OR_W_DIMENSION);
    set(&l, "maxTextureArrayLayers", dc.D3D12_REQ_TEXTURE2D_ARRAY_AXIS_DIMENSION);
    set(&l, "maxUniformBufferBindingSize", dc.D3D12_REQ_CONSTANT_BUFFER_ELEMENT_COUNT * 16);
    set(&l, "minUniformBufferOffsetAlignment", dc.D3D12_CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT);
    // The emitter gives `SV_VertexID` and `SV_InstanceID` input rows after the attributes', and a vertex shader has 32 input
    // registers, so the attributes keep two free (as Dawn does: WebGPU does not count the built-ins against the limit).
    set(&l, "maxVertexAttributes", dc.D3D12_VS_INPUT_REGISTER_COUNT - 2);
    set(&l, "maxColorAttachments", dc.D3D12_SIMULTANEOUS_RENDER_TARGET_COUNT);
    set(&l, "maxComputeWorkgroupStorageSize", dc.D3D12_CS_TGSM_REGISTER_COUNT * 4);
    set(&l, "maxComputeInvocationsPerWorkgroup", dc.D3D12_CS_THREAD_GROUP_MAX_THREADS_PER_GROUP);
    set(&l, "maxComputeWorkgroupSizeX", dc.D3D12_CS_THREAD_GROUP_MAX_X);
    set(&l, "maxComputeWorkgroupSizeY", dc.D3D12_CS_THREAD_GROUP_MAX_Y);
    set(&l, "maxComputeWorkgroupSizeZ", dc.D3D12_CS_THREAD_GROUP_MAX_Z);
    set(&l, "maxComputeWorkgroupsPerDimension", dc.D3D12_CS_DISPATCH_MAX_THREAD_GROUPS_PER_DIMENSION);
    return l;
}

/// An adapter: the instance it was enumerated from and what the port read from it.
pub const Adapter = struct {
    instance: *const d3d_instance.Instance,
    desc: Description,

    /// What adapter selection weighs.
    pub fn candidate(self: *const Adapter) adapter_mod.Candidate {
        return .{
            .name = self.desc.name(),
            .device_type = deviceType(&self.desc),
            .backend = c.WGPUBackendType_D3D12,
            .meets_requirements = meetsRequirements(&self.desc),
            .unmet_limit = adapter_mod.shortfall(&limitsFor(&self.desc)),
        };
    }

    /// What `wgpuAdapterGetInfo` reports: the adapter's name and the user-mode driver's version.
    pub fn identity(self: *const Adapter) adapter_mod.Identity {
        const has_subgroups = self.features().contains(.subgroups);
        return .{
            .name = self.desc.name(),
            .driver = "",
            .driver_info = self.desc.driver(),
            .backend = c.WGPUBackendType_D3D12,
            .device_type = deviceType(&self.desc),
            .vendor_id = self.desc.vendor_id,
            .device_id = self.desc.device_id,
            .subgroup_min_size = if (has_subgroups) self.desc.wave_lane_min else 0,
            .subgroup_max_size = if (has_subgroups) self.desc.wave_lane_max else 0,
        };
    }

    /// The features whose slice has landed and the device has (`docs/design/d3d12-backend.md`, "Native features on D3D12"): with
    /// textures, `depth32float-stencil8` where the format is offered; with queries, `timestamp-query` where the direct queue has
    /// timestamps, and with it `timestamp-query-inside-passes` (`EndQuery` may be recorded between any two draws or dispatches);
    /// `float32-filterable`, `float32-blendable` and `bgra8unorm-storage` from the format table as on Vulkan (`SHADER_SAMPLE`,
    /// `BLENDABLE`, `UAV_TYPED_STORE`);
    /// `rg11b10ufloat-renderable`, `texture-formats-tier1` and `-tier2` from the format table's tiers (`format.tier1Supported`),
    /// where a storage format counts as usable in shaders when it has typed UAV loads, since a read-only storage texture is a UAV
    /// the shader loads from (`wgsl/dxil/resources.zig`); with N5 `immediates` everywhere (16 root constants, which every root signature has
    /// room for); with N6 `indirect_first_instance` everywhere (`ExecuteIndirect` takes the record's start instance); with N7
    /// `multi_draw_indirect` and `multi_draw_indirect_count` everywhere (`ExecuteIndirect` takes a most and a count buffer); with N8
    /// `binding_arrays` everywhere (a descriptor range of the array's count, indexed by a handle made at the use, and null
    /// descriptors); with N11 `depth_clip_control`, `clip_distances` and `dual_source_blending` everywhere (`DepthClipEnable`,
    /// `SV_ClipDistance` and the `SRC1` blend factors are in every feature level); with N12 `shader_f16` where the device has
    /// shader model 6.2, which the emitter writes an entry point that uses `f16` in, and native 16-bit shader operations; with N13
    /// `subgroups` where the device has wave operations (`WaveOps`, shader model 6.0, which every device here has). With N14b
    /// `shader_int64` where it has `Int64ShaderOps` and `shader_int64_atomics` where it also has shader model 6.6 and the group-shared
    /// 64-bit atomics (`shaderInt64AtomicsSupported`).
    pub fn features(self: *const Adapter) FeatureSet {
        const fs = &self.desc.formats;
        var out: FeatureSet = .empty;
        if (format.depth32Stencil8Supported(fs)) out.insert(.depth32_float_stencil8);
        if (self.desc.timestamp_frequency != 0) out.setUnion(.initMany(&.{ .timestamp_query, .timestamp_query_inside_passes }));
        if (format.rg11b10RenderableSupported(fs)) out.insert(.rg11b10_ufloat_renderable);
        if (format.float32FilterableSupported(fs)) out.insert(.float32_filterable);
        if (format.float32BlendableSupported(fs)) out.insert(.float32_blendable);
        if (format.bgra8StorageSupported(fs)) out.insert(.bgra8_unorm_storage);
        if (format.tier1Supported(fs, format.tier1StorageLoadable(fs))) {
            out.insert(.texture_formats_tier1);
            if (format.tier2Supported(fs)) out.insert(.texture_formats_tier2);
        }
        out.insert(.immediates);
        out.insert(.indirect_first_instance);
        out.setUnion(.initMany(&.{ .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays }));
        out.setUnion(.initMany(&.{ .depth_clip_control, .clip_distances, .dual_source_blending }));
        if (shaderF16Supported(&self.desc)) out.insert(.shader_f16);
        if (self.desc.wave_ops) out.insert(.subgroups);
        if (self.desc.int64_ops) out.insert(.shader_int64);
        if (shaderInt64AtomicsSupported(&self.desc)) out.insert(.shader_int64_atomics);
        return out;
    }

    /// The limits it offers (`limitsFor`).
    pub fn limits(self: *const Adapter) Limits {
        return limitsFor(&self.desc);
    }

    /// What the device offers of each format, read when the adapter was described.
    pub fn formats(self: *const Adapter) format.Formats {
        return self.desc.formats;
    }

    /// The most draws one multi-draw may make: `ExecuteIndirect` takes any count, so the port's bound.
    pub fn maxMultiDrawCount(_: *const Adapter) u32 {
        return adapter_mod.max_multi_draw_count;
    }

    /// Nanoseconds per timestamp tick, 0 when the queue has no timestamps.
    pub fn timestampPeriod(self: *const Adapter) f32 {
        if (self.desc.timestamp_frequency == 0) return 0;
        return @floatCast(1e9 / @as(f64, @floatFromInt(self.desc.timestamp_frequency)));
    }

    /// Nothing: `needs` is read from SPIR-V capabilities, and what a DXIL container needs of the device is in its `SFI0` features,
    /// which the runtime checks when a pipeline is made.
    pub fn shaderLacks(_: *const Adapter, _: shader.Needs) ?[]const u8 {
        return null;
    }

    /// Nothing: every D3D12 device's direct queue presents.
    pub fn presentLack(_: *const Adapter) ?[]const u8 {
        return null;
    }

    /// What a window's or a composition surface offers the adapter (`d3d12/surface.zig`).
    pub fn surfaceCaps(self: *const Adapter, target: d3d_instance.Target) ?surface.Caps {
        return d3d_surface.capsOf(target.tears(self.instance.tearing));
    }

    /// The window's client size now.
    pub fn currentExtent(self: *const Adapter, target: d3d_instance.Target) surface.Now {
        return d3d_surface.currentExtent(self.instance.entry, target);
    }
};

// ---------------------------------------------------------------- tests

const t = std.testing;

fn named(text: []const u8) Description {
    var d: Description = .{};
    d.setName(text);
    return d;
}

test "a device at feature level 11_0 with shader model 6.0 and binding tier 2 is accepted, and nothing less" {
    var d = named("gpu");
    try t.expect(accepts(&d));
    d.shader_model = dc.D3D_SHADER_MODEL_6_0;
    d.binding_tier = dc.D3D12_RESOURCE_BINDING_TIER_2;
    d.feature_level = dc.D3D_FEATURE_LEVEL_11_0;
    try t.expect(accepts(&d));
    d.shader_model = dc.D3D_SHADER_MODEL_5_1;
    try t.expect(!accepts(&d));
    d = named("gpu");
    d.binding_tier = dc.D3D12_RESOURCE_BINDING_TIER_1;
    try t.expect(!accepts(&d));
    d = named("gpu");
    d.device = false;
    try t.expect(!accepts(&d));
}

test "WARP is a CPU, a GPU sharing the CPU's memory is integrated, any other discrete" {
    var d = named("gpu");
    try t.expectEqual(adapter_mod.DeviceType.discrete, deviceType(&d));
    d.uma = true;
    try t.expectEqual(adapter_mod.DeviceType.integrated, deviceType(&d));
    d.software = true;
    try t.expectEqual(adapter_mod.DeviceType.cpu, deviceType(&d));
}

test "the limits are WebGPU's defaults raised to D3D12's fixed ones, and clear every default" {
    const d = named("gpu");
    const l = limitsFor(&d);
    try t.expect(adapter_mod.shortfall(&l) == null);
    try t.expectEqual(@as(u32, 16384), l.maxTextureDimension2D);
    try t.expectEqual(@as(u32, 2048), l.maxTextureDimension3D);
    try t.expectEqual(@as(u32, 2048), l.maxTextureArrayLayers);
    try t.expectEqual(@as(u64, 65536), l.maxUniformBufferBindingSize);
    try t.expectEqual(@as(u32, 256), l.minUniformBufferOffsetAlignment);
    try t.expectEqual(@as(u32, 30), l.maxVertexAttributes);
    try t.expectEqual(@as(u32, 32768), l.maxComputeWorkgroupStorageSize);
    try t.expectEqual(@as(u32, 1024), l.maxComputeInvocationsPerWorkgroup);
    try t.expectEqual(@as(u32, 64), l.maxComputeWorkgroupSizeZ);
    try t.expectEqual(adapter_mod.defaultLimits().maxStorageBuffersPerShaderStage, l.maxStorageBuffersPerShaderStage);
}

test "the buffer limits follow the address bits a resource may span and the adapter's memory" {
    // WARP spans 32 bits: 4 GiB less the 64 KiB a heap of its own rounds up to; views bind it all.
    var d = named("Microsoft Basic Render Driver");
    d.va_bits_per_resource = 32;
    d.shared_system_memory = 16 << 30;
    var l = limitsFor(&d);
    try t.expectEqual(@as(u64, (4 << 30) - 65536), l.maxBufferSize);
    try t.expectEqual(@as(u64, (4 << 30) - 65536), l.maxStorageBufferBindingSize);
    // The Arc spans 44 bits, so the adapter's memory bounds a buffer, and a raw view's 32-bit byte size a binding.
    d.va_bits_per_resource = 44;
    d.dedicated_video_memory = 128 << 20;
    l = limitsFor(&d);
    try t.expectEqual(@as(u64, (16 << 30) + (128 << 20)), l.maxBufferSize);
    try t.expectEqual(@as(u64, (4 << 30) - 4), l.maxStorageBufferBindingSize);
    try t.expectEqual(@as(u64, 65536), l.maxUniformBufferBindingSize);
    // An adapter with less memory than WebGPU's default buffer is no WebGPU adapter.
    d.shared_system_memory = 64 << 20;
    try t.expectEqualStrings("maxBufferSize", adapter_mod.shortfall(&limitsFor(&d)).?);
}

test "a candidate and an identity carry the name, the type, the ids and the driver version" {
    var a: Adapter = .{ .instance = undefined, .desc = named("Microsoft Basic Render Driver") };
    a.desc.software = true;
    a.desc.vendor_id = 0x1414;
    a.desc.device_id = 0x8c;
    a.desc.setDriverVersion(0x000a_0000_6578_0001);
    const cand = a.candidate();
    try t.expectEqualStrings("Microsoft Basic Render Driver", cand.name);
    try t.expectEqual(adapter_mod.DeviceType.cpu, cand.device_type);
    try t.expectEqual(@as(c.WGPUBackendType, c.WGPUBackendType_D3D12), cand.backend);
    try t.expect(cand.accepted());
    const id = a.identity();
    try t.expectEqualStrings("10.0.25976.1", id.driver_info);
    try t.expectEqualStrings("", id.driver);
    try t.expectEqual(@as(u32, 0x1414), id.vendor_id);
    try t.expectEqual(@as(u32, 0x8c), id.device_id);
    try t.expectEqual(@as(c.WGPUBackendType, c.WGPUBackendType_D3D12), id.backend);
    // The formats are the described ones; with depth32float-stencil8 among them, so is its feature. Timestamps, inside passes
    // too, come with a queue that has a timestamp frequency. Immediates, indirect_first_instance, the multi-draws, binding arrays and
    // N11's three come always, and shader_f16 with the description's shader model 6.7 and native 16-bit operations, subgroups with wave
    // operations and, with 64-bit integer operations, shader_int64 and shader_int64_atomics (shader model 6.6 and the group-shared ones).
    try t.expect(a.features().eql(.initMany(&.{ .timestamp_query, .timestamp_query_inside_passes, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64, .shader_int64_atomics })));
    try t.expect(format.resolve(c.WGPUTextureFormat_R32Float, &a.formats()) == null);
    a.desc.formats.set(c.WGPUTextureFormat_Depth32FloatStencil8, .{ .native = dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT, .caps = .initMany(&.{ .sampled, .depth_stencil_attachment }) });
    a.desc.timestamp_frequency = 0;
    try t.expect(a.features().eql(.initMany(&.{ .depth32_float_stencil8, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64, .shader_int64_atomics })));
    try t.expectEqual(@as(f32, 0), a.timestampPeriod());
    try t.expect(format.resolve(c.WGPUTextureFormat_Depth32FloatStencil8, &a.formats()) != null);
    try t.expect(a.shaderLacks(.{}) == null);
    try t.expect(a.presentLack() == null);
}

/// A device that supports every bit of every format, but for `weak`, which lacks `s1_off` and `s2_off`.
const Supports = struct {
    weak: d3d_format.Dxgi = dc.DXGI_FORMAT_UNKNOWN,
    s1_off: u32 = 0,
    s2_off: u32 = 0,

    pub fn support(self: Supports, f: d3d_format.Dxgi) ?d3d_format.Support {
        if (f == self.weak) return .{ .s1 = ~self.s1_off, .s2 = ~self.s2_off };
        return .{ .s1 = ~@as(u32, 0), .s2 = ~@as(u32, 0) };
    }
};

fn featuresWith(s: Supports, timestamps: bool) FeatureSet {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    a.desc.formats = d3d_format.formatsOf(s);
    a.desc.timestamp_frequency = if (timestamps) 10_000_000 else 0;
    return a.features();
}

test "timestamps inside passes come with timestamps: EndQuery is allowed between draws and dispatches" {
    try t.expect(featuresWith(.{}, true).supersetOf(.initMany(&.{ .timestamp_query, .timestamp_query_inside_passes })));
    const none = featuresWith(.{}, false);
    try t.expect(!none.contains(.timestamp_query) and !none.contains(.timestamp_query_inside_passes));
}

test "the texture format tiers follow typed UAV store and load of their formats, and rg11b10ufloat-renderable its blending" {
    const uav_load: u32 = dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_LOAD;
    var set = featuresWith(.{}, true);
    try t.expect(set.supersetOf(.initMany(&.{ .rg11b10_ufloat_renderable, .texture_formats_tier1, .texture_formats_tier2 })));
    // A read-write format without typed UAV loads: tier1 stays, tier2 goes.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R32G32B32A32_UINT, .s2_off = uav_load }, true);
    try t.expect(set.contains(.texture_formats_tier1) and !set.contains(.texture_formats_tier2));
    // A tier1 storage format without typed UAV loads: neither, since a read-only storage texture is a UAV the shader loads from.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R8G8_UNORM, .s2_off = uav_load }, true);
    try t.expect(!set.contains(.texture_formats_tier1) and !set.contains(.texture_formats_tier2) and set.contains(.rg11b10_ufloat_renderable));
    // A tier1 storage format without typed UAV stores: neither.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R8G8_UNORM, .s2_off = dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE }, true);
    try t.expect(!set.contains(.texture_formats_tier1));
    // rg11b10ufloat that does not blend: no tier and no rg11b10ufloat-renderable.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R11G11B10_FLOAT, .s1_off = dc.D3D12_FORMAT_SUPPORT1_BLENDABLE }, true);
    try t.expect(!set.contains(.rg11b10_ufloat_renderable) and !set.contains(.texture_formats_tier1));
}

test "float32-filterable, float32-blendable and bgra8unorm-storage follow the format table" {
    const all = featuresWith(.{}, true);
    try t.expect(all.supersetOf(.initMany(&.{ .float32_filterable, .float32_blendable, .bgra8_unorm_storage })));
    // A float32 format that samples but does not filter: blendable stays.
    var set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R32G32_FLOAT, .s1_off = dc.D3D12_FORMAT_SUPPORT1_SHADER_SAMPLE }, true);
    try t.expect(!set.contains(.float32_filterable) and set.contains(.float32_blendable));
    // One that renders but does not blend: filterable stays.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_R32_FLOAT, .s1_off = dc.D3D12_FORMAT_SUPPORT1_BLENDABLE }, true);
    try t.expect(set.contains(.float32_filterable) and !set.contains(.float32_blendable));
    // bgra8unorm without typed UAV stores.
    set = featuresWith(.{ .weak = dc.DXGI_FORMAT_B8G8R8A8_UNORM, .s2_off = dc.D3D12_FORMAT_SUPPORT2_UAV_TYPED_STORE }, true);
    try t.expect(!set.contains(.bgra8_unorm_storage) and set.contains(.float32_filterable));
}

test "subgroups need wave operations" {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    try t.expect(a.features().contains(.subgroups));
    a.desc.wave_ops = false;
    try t.expect(!a.features().contains(.subgroups));
}

test "the adapter's info carries the wave sizes with subgroups, and 0 without" {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    a.desc.wave_lane_min = 16;
    a.desc.wave_lane_max = 64;
    const info = try adapter_mod.fillInfo(t.allocator, a.identity());
    defer adapter_mod.freeInfo(t.allocator, info);
    try t.expectEqual(@as(u32, 16), info.subgroupMinSize);
    try t.expectEqual(@as(u32, 64), info.subgroupMaxSize);
    a.desc.wave_ops = false;
    const none = try adapter_mod.fillInfo(t.allocator, a.identity());
    defer adapter_mod.freeInfo(t.allocator, none);
    try t.expectEqual(@as(u32, 0), none.subgroupMinSize);
    try t.expectEqual(@as(u32, 0), none.subgroupMaxSize);
}

test "shader-f16 needs shader model 6.2 and native 16-bit shader operations" {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    a.desc.shader_model = dc.D3D_SHADER_MODEL_6_2;
    try t.expect(a.features().contains(.shader_f16));
    a.desc.shader_model = dc.D3D_SHADER_MODEL_6_1;
    try t.expect(!a.features().contains(.shader_f16));
    a.desc.shader_model = dc.D3D_SHADER_MODEL_6_7;
    a.desc.native_16bit = false;
    try t.expect(!a.features().contains(.shader_f16));
}

test "the timestamp period is the queue's tick in nanoseconds, and 0 without timestamps" {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    a.desc.timestamp_frequency = 10_000_000;
    try t.expectEqual(@as(f32, 100), a.timestampPeriod());
    a.desc.timestamp_frequency = 0;
    try t.expectEqual(@as(f32, 0), a.timestampPeriod());
}

test "a name longer than the description keeps what fits" {
    var d: Description = .{};
    const long: [300]u8 = @splat('x');
    d.setName(&long);
    try t.expectEqual(@as(usize, 256), d.name().len);
}

test "shader-int64 needs Int64ShaderOps, shader-int64-atomics also shader model 6.6 and 64-bit atomics on group-shared memory" {
    var a: Adapter = .{ .instance = undefined, .desc = named("gpu") };
    try t.expect(a.features().contains(.shader_int64) and a.features().contains(.shader_int64_atomics));
    a.desc.atomic_int64_group_shared = false;
    try t.expect(a.features().contains(.shader_int64) and !a.features().contains(.shader_int64_atomics));
    a.desc.atomic_int64_group_shared = true;
    a.desc.shader_model = dc.D3D_SHADER_MODEL_6_5;
    try t.expect(a.features().contains(.shader_int64) and !a.features().contains(.shader_int64_atomics));
    a.desc.shader_model = dc.D3D_SHADER_MODEL_6_6;
    try t.expect(a.features().contains(.shader_int64_atomics));
    // The atomics are no use without the type.
    a.desc.int64_ops = false;
    try t.expect(!a.features().contains(.shader_int64) and !a.features().contains(.shader_int64_atomics));
}
