//! Adapters: which physical devices the port accepts, how they rank, what they report (info, features, limits) and the
//! `requestDevice` rules. Selection, ranking, info and the limits mapping are pure functions of a `Description`, so their tests
//! need no Vulkan.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const format = @import("format.zig");
const vk_format = @import("vulkan/format.zig");
const shader_abi = @import("shader_abi");
const Instance = @import("instance.zig").Instance;
const Device = @import("device.zig").Device;

const Allocator = std.mem.Allocator;
const vc = vk.c;

/// The features the port requires, plus the optional ones it enables when present. `robustImageAccess`,
/// `shaderDemoteToHelperInvocation` and `shaderZeroInitializeWorkgroupMemory` are not here: Vulkan 1.3 requires them, so the device
/// enables them without asking.
pub const Features = struct {
    independent_blend: bool = false,
    fragment_stores_and_atomics: bool = false,
    full_draw_index_uint32: bool = false,
    depth_bias_clamp: bool = false,
    robust_buffer_access: bool = false,
    /// `VkPhysicalDeviceVulkan12Features.uniformBufferStandardLayout`.
    uniform_buffer_standard_layout: bool = false,
    sampler_anisotropy: bool = false,
    /// Needed by a module with a storage texture of a format outside the base set (`spirv-emitter.md`, "Capabilities").
    shader_storage_image_extended_formats: bool = false,
    /// Needed by a module that writes a `bgra8unorm` storage texture.
    shader_storage_image_write_without_format: bool = false,
    /// Needed by a module with `sample_index` or `sample` interpolation.
    sample_rate_shading: bool = false,
};

/// Everything the port reads from a physical device. Real devices fill it with `describe`; tests build it by hand.
pub const Description = struct {
    api_version: u32 = vk.required_version,
    device_type: vc.VkPhysicalDeviceType = vc.VK_PHYSICAL_DEVICE_TYPE_OTHER,
    vendor_id: u32 = 0,
    device_id: u32 = 0,
    device_name: [256]u8 = @splat(0),
    driver_name: [256]u8 = @splat(0),
    driver_info: [256]u8 = @splat(0),
    /// The first queue family with graphics and compute, if any.
    queue_family: ?u32 = 0,
    /// `timestampValidBits` of that family: how many low bits of a timestamp mean something (0: it writes none).
    timestamp_valid_bits: u32 = 64,
    features: Features = .{
        .independent_blend = true,
        .fragment_stores_and_atomics = true,
        .full_draw_index_uint32 = true,
        .depth_bias_clamp = true,
        .robust_buffer_access = true,
        .uniform_buffer_standard_layout = true,
        .sampler_anisotropy = true,
        .shader_storage_image_extended_formats = true,
        .shader_storage_image_write_without_format = true,
        .sample_rate_shading = true,
    },
    limits: vc.VkPhysicalDeviceLimits = typicalLimits(),
    /// The memory types and heaps.
    memory: vc.VkPhysicalDeviceMemoryProperties = typicalMemory(),
    /// `VkPhysicalDeviceMaintenance4Properties.maxBufferSize`.
    max_buffer_size: u64 = 1 << 32,
    /// Whether the device offers `VK_KHR_swapchain`.
    has_swapchain: bool = false,
    /// What the device can do with each VkFormat the format table uses (`optimalTilingFeatures`); everything by default.
    format_props: vk_format.Props = .{},
    /// The sample counts per kind of image (`VkPhysicalDeviceLimits` and `framebufferIntegerColorSampleCounts`).
    sample_counts: vk_format.SampleCounts = .{},

    /// `deviceName` as a slice.
    pub fn name(self: *const Description) []const u8 {
        return std.mem.sliceTo(&self.device_name, 0);
    }
};

fn fixedText(dst: *[256]u8, src: []const u8) void {
    dst.* = @splat(0);
    const n = @min(src.len, dst.len - 1);
    @memcpy(dst[0..n], src[0..n]);
}

/// Sets the device name of a hand-built description.
pub fn setName(d: *Description, text: []const u8) void {
    fixedText(&d.device_name, text);
}

/// Reads `physical` through the instance's entry points. Allocates only temporarily, from `gpa`.
pub fn describe(gpa: Allocator, fns: *const vk.InstanceFns, physical: vc.VkPhysicalDevice) (vk.Error || Allocator.Error)!Description {
    var d: Description = .{};

    var v12p: vc.VkPhysicalDeviceVulkan12Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES };
    var m4: vc.VkPhysicalDeviceMaintenance4Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES, .pNext = &v12p };
    var drv: vc.VkPhysicalDeviceDriverProperties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES, .pNext = &m4 };
    var props: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &drv };
    fns.vkGetPhysicalDeviceProperties2.?(physical, &props);
    d.api_version = props.properties.apiVersion;
    d.device_type = props.properties.deviceType;
    d.vendor_id = props.properties.vendorID;
    d.device_id = props.properties.deviceID;
    d.device_name = props.properties.deviceName;
    d.driver_name = drv.driverName;
    d.driver_info = drv.driverInfo;
    d.limits = props.properties.limits;
    d.max_buffer_size = m4.maxBufferSize;
    d.sample_counts = .of(&props.properties.limits, v12p.framebufferIntegerColorSampleCounts);
    fns.vkGetPhysicalDeviceMemoryProperties.?(physical, &d.memory);
    d.format_props = vk_format.Props.query(fns, physical);

    var v12: vc.VkPhysicalDeviceVulkan12Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES };
    var feats: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &v12 };
    fns.vkGetPhysicalDeviceFeatures2.?(physical, &feats);
    d.features = .{
        .independent_blend = feats.features.independentBlend != 0,
        .fragment_stores_and_atomics = feats.features.fragmentStoresAndAtomics != 0,
        .full_draw_index_uint32 = feats.features.fullDrawIndexUint32 != 0,
        .depth_bias_clamp = feats.features.depthBiasClamp != 0,
        .robust_buffer_access = feats.features.robustBufferAccess != 0,
        .uniform_buffer_standard_layout = v12.uniformBufferStandardLayout != 0,
        .sampler_anisotropy = feats.features.samplerAnisotropy != 0,
        .shader_storage_image_extended_formats = feats.features.shaderStorageImageExtendedFormats != 0,
        .shader_storage_image_write_without_format = feats.features.shaderStorageImageWriteWithoutFormat != 0,
        .sample_rate_shading = feats.features.sampleRateShading != 0,
    };

    var family_count: u32 = 0;
    fns.vkGetPhysicalDeviceQueueFamilyProperties.?(physical, &family_count, null);
    const families = try gpa.alloc(vc.VkQueueFamilyProperties, family_count);
    defer gpa.free(families);
    fns.vkGetPhysicalDeviceQueueFamilyProperties.?(physical, &family_count, families.ptr);
    const wanted = vc.VK_QUEUE_GRAPHICS_BIT | vc.VK_QUEUE_COMPUTE_BIT;
    d.queue_family = for (families[0..family_count], 0..) |f, i| {
        if (f.queueFlags & wanted == wanted) break @as(u32, @intCast(i));
    } else null;
    d.timestamp_valid_bits = if (d.queue_family) |q| families[q].timestampValidBits else 0;

    var ext_count: u32 = 0;
    try vk.call(fns.vkEnumerateDeviceExtensionProperties, .{ physical, null, &ext_count, null });
    const exts = try gpa.alloc(vc.VkExtensionProperties, ext_count);
    defer gpa.free(exts);
    try vk.call(fns.vkEnumerateDeviceExtensionProperties, .{ physical, null, &ext_count, exts.ptr });
    d.has_swapchain = hasExtension(exts[0..ext_count], "VK_KHR_swapchain");
    return d;
}

/// Whether `list` names the extension `wanted`.
pub fn hasExtension(list: []const vc.VkExtensionProperties, wanted: []const u8) bool {
    for (list) |*e| if (std.mem.eql(u8, std.mem.sliceTo(&e.extensionName, 0), wanted)) return true;
    return false;
}

// ---------------------------------------------------------------- selection

/// Whether the port can run on `d`: Vulkan 1.3, a graphics and compute queue family, the features wgz's pipelines need, and at
/// least WebGPU's default limits (see `unmetLimit`).
pub fn accepts(d: *const Description) bool {
    return meetsRequirements(d) and unmetLimit(d) == null;
}

/// Everything `accepts` asks except the limits.
pub fn meetsRequirements(d: *const Description) bool {
    return d.api_version >= vk.required_version and d.queue_family != null and
        d.features.independent_blend and d.features.fragment_stores_and_atomics and
        d.features.full_draw_index_uint32 and d.features.depth_bias_clamp and
        d.features.robust_buffer_access and d.features.uniform_buffer_standard_layout;
}

/// The first device in `descs` that is acceptable but for its limits, with the limit it falls short on; the reason to give when
/// nothing is accepted.
pub fn limitRejection(descs: []const Description) ?struct { index: usize, limit: []const u8 } {
    for (descs, 0..) |*d, i| {
        if (meetsRequirements(d)) if (unmetLimit(d)) |l| return .{ .index = i, .limit = l };
    }
    return null;
}

/// Why no adapter was chosen.
pub const SelectError = error{
    /// `backendType` named a backend other than Vulkan.
    BackendUnavailable,
    /// No accepted device fits the request.
    NoAdapter,
};

/// What a `requestAdapter` asks for.
pub const Request = struct {
    low_power: bool = false,
    force_fallback: bool = false,
    backend: c.WGPUBackendType = c.WGPUBackendType_Undefined,
};

/// Lower ranks are preferred: discrete, then integrated, virtual and CPU; `low_power` puts integrated first.
pub fn rank(device_type: vc.VkPhysicalDeviceType, low_power: bool) u8 {
    return switch (device_type) {
        vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => if (low_power) 1 else 0,
        vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => if (low_power) 0 else 1,
        vc.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => 2,
        vc.VK_PHYSICAL_DEVICE_TYPE_CPU => 3,
        else => 4,
    };
}

/// The index in `descs` of the adapter `req` gets: accepted devices only, only CPU devices when a fallback is forced, the best
/// rank first and the enumeration order among equals.
pub fn select(descs: []const Description, req: Request) SelectError!usize {
    if (req.backend != c.WGPUBackendType_Undefined and req.backend != c.WGPUBackendType_Vulkan) return error.BackendUnavailable;
    var best: ?usize = null;
    for (descs, 0..) |*d, i| {
        if (!accepts(d)) continue;
        if (req.force_fallback and d.device_type != vc.VK_PHYSICAL_DEVICE_TYPE_CPU) continue;
        if (best == null or rank(d.device_type, req.low_power) < rank(descs[best.?].device_type, req.low_power)) best = i;
    }
    return best orelse error.NoAdapter;
}

// ---------------------------------------------------------------- info

fn adapterType(device_type: vc.VkPhysicalDeviceType) c.WGPUAdapterType {
    return switch (device_type) {
        vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => c.WGPUAdapterType_DiscreteGPU,
        vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => c.WGPUAdapterType_IntegratedGPU,
        vc.VK_PHYSICAL_DEVICE_TYPE_CPU => c.WGPUAdapterType_CPU,
        else => c.WGPUAdapterType_Unknown,
    };
}

fn ownedView(gpa: Allocator, text: []const u8) Allocator.Error!c.WGPUStringView {
    if (text.len == 0) return .{ .data = null, .length = 0 };
    return .{ .data = (try gpa.dupe(u8, text)).ptr, .length = text.len };
}

fn freeView(gpa: Allocator, v: c.WGPUStringView) void {
    if (v.length != 0) gpa.free(v.data[0..v.length]);
}

/// The `WGPUAdapterInfo` of `d`: `device` is the device name and `description` the driver name and info; `vendor` and
/// `architecture` are empty. The strings are allocated from `gpa` and released by `freeInfo`.
pub fn fillInfo(gpa: Allocator, d: *const Description) Allocator.Error!c.WGPUAdapterInfo {
    const device = try ownedView(gpa, d.name());
    errdefer freeView(gpa, device);
    const driver = std.mem.sliceTo(&d.driver_name, 0);
    const driver_info = std.mem.sliceTo(&d.driver_info, 0);
    var buf: [520]u8 = undefined;
    const text = if (driver_info.len == 0) driver else std.fmt.bufPrint(&buf, "{s} {s}", .{ driver, driver_info }) catch driver;
    return .{
        .device = device,
        .description = try ownedView(gpa, text),
        .backendType = c.WGPUBackendType_Vulkan,
        .adapterType = adapterType(d.device_type),
        .vendorID = d.vendor_id,
        .deviceID = d.device_id,
    };
}

/// Releases the strings `fillInfo` allocated.
pub fn freeInfo(gpa: Allocator, info: c.WGPUAdapterInfo) void {
    freeView(gpa, info.vendor);
    freeView(gpa, info.architecture);
    freeView(gpa, info.device);
    freeView(gpa, info.description);
}

// ---------------------------------------------------------------- features

/// A device feature: webgpu.h's and wgz's own (`shader_abi.Feature`, docs/design/native-features.md). The port reports the ones
/// `featuresFor` lists.
pub const Feature = shader_abi.Feature;

/// A set of features.
pub const FeatureSet = shader_abi.FeatureSet;

/// The feature behind a `WGPUFeatureName` or a wgz feature value, or null for a value that names none.
pub fn featureFromName(n: c.WGPUFeatureName) ?Feature {
    return Feature.fromValue(n);
}

/// What `d` reports: a feature when the Vulkan device supports it and the slice that implements it has landed: `timestamp_query`
/// (c5: the device writes timestamps from graphics and compute, its queue family has valid bits, and `timestampPeriod` is above 0)
/// and with it `timestamp_query_inside_passes` (N3: Vulkan writes timestamps inside a render pass on any such device; not on
/// Android, whose tile-based GPUs run a pass's draws per tile, so a timestamp between two draws measures nothing),
/// `depth32float_stencil8` (c3), and from c4 `float32_filterable`, `float32_blendable` and `bgra8_unorm_storage` (each from the Vulkan
/// format capabilities of the formats it names, `formatsFor`); from N4 `rg11b10ufloat_renderable`, `texture_formats_tier1` and
/// `texture_formats_tier2` (the format table's tiers, `format.tier1Supported`). The features the front end lacks are not
/// reported; wgz's own features join as their slices land (native-features.md, "Slices").
pub fn featuresFor(d: *const Description) FeatureSet {
    var set: FeatureSet = .empty;
    if (d.limits.timestampComputeAndGraphics != 0 and d.timestamp_valid_bits != 0 and d.limits.timestampPeriod > 0) {
        set.insert(.timestamp_query);
        if (comptime !builtin.target.abi.isAndroid()) set.insert(.timestamp_query_inside_passes);
    }
    const formats = formatsFor(d);
    if (format.depth32Stencil8Supported(&formats)) set.insert(.depth32_float_stencil8);
    if (format.float32FilterableSupported(&formats)) set.insert(.float32_filterable);
    if (format.float32BlendableSupported(&formats)) set.insert(.float32_blendable);
    if (format.bgra8StorageSupported(&formats)) set.insert(.bgra8_unorm_storage);
    if (format.rg11b10RenderableSupported(&formats)) set.insert(.rg11b10_ufloat_renderable);
    if (format.tier1Supported(&formats, d.features.shader_storage_image_extended_formats)) {
        set.insert(.texture_formats_tier1);
        if (format.tier2Supported(&formats)) set.insert(.texture_formats_tier2);
    }
    return set;
}

/// What `d` offers of each format (`vulkan/format.zig`, from its format features and sample counts).
pub fn formatsFor(d: *const Description) format.Formats {
    return vk_format.formatsOf(&d.format_props, d.sample_counts);
}

/// Adds to `set` the features its features imply (WebGPU's "Feature Dependencies": a device created with one has the other):
/// `texture_formats_tier2` implies `texture_formats_tier1`, which implies `rg11b10_ufloat_renderable`. `featuresFor` reports
/// none without what it implies, so the adapter has them all.
pub fn withImplied(set: *FeatureSet) void {
    if (set.contains(.texture_formats_tier2)) set.insert(.texture_formats_tier1);
    if (set.contains(.texture_formats_tier1)) set.insert(.rg11b10_ufloat_renderable);
}

// ---------------------------------------------------------------- limits

/// The limits struct of `webgpu.h`.
pub const Limits = c.WGPULimits;

const undefined_u32: u32 = std.math.maxInt(u32);
const undefined_u64: u64 = std.math.maxInt(u64);

const Class = enum {
    /// Larger is better.
    maximum,
    /// Smaller is better.
    alignment,
};

const Row = struct { name: []const u8, class: Class, default: u64 };

/// WebGPU's default for every limit it defines.
const rows = [_]Row{
    .{ .name = "maxTextureDimension1D", .class = .maximum, .default = 8192 },
    .{ .name = "maxTextureDimension2D", .class = .maximum, .default = 8192 },
    .{ .name = "maxTextureDimension3D", .class = .maximum, .default = 2048 },
    .{ .name = "maxTextureArrayLayers", .class = .maximum, .default = 256 },
    .{ .name = "maxBindGroups", .class = .maximum, .default = 4 },
    .{ .name = "maxBindGroupsPlusVertexBuffers", .class = .maximum, .default = 24 },
    .{ .name = "maxBindingsPerBindGroup", .class = .maximum, .default = 1000 },
    .{ .name = "maxDynamicUniformBuffersPerPipelineLayout", .class = .maximum, .default = 8 },
    .{ .name = "maxDynamicStorageBuffersPerPipelineLayout", .class = .maximum, .default = 4 },
    .{ .name = "maxSampledTexturesPerShaderStage", .class = .maximum, .default = 16 },
    .{ .name = "maxSamplersPerShaderStage", .class = .maximum, .default = 16 },
    .{ .name = "maxStorageBuffersPerShaderStage", .class = .maximum, .default = 8 },
    .{ .name = "maxStorageTexturesPerShaderStage", .class = .maximum, .default = 4 },
    .{ .name = "maxUniformBuffersPerShaderStage", .class = .maximum, .default = 12 },
    .{ .name = "maxUniformBufferBindingSize", .class = .maximum, .default = 65536 },
    .{ .name = "maxStorageBufferBindingSize", .class = .maximum, .default = 134217728 },
    .{ .name = "minUniformBufferOffsetAlignment", .class = .alignment, .default = 256 },
    .{ .name = "minStorageBufferOffsetAlignment", .class = .alignment, .default = 256 },
    .{ .name = "maxVertexBuffers", .class = .maximum, .default = 8 },
    .{ .name = "maxBufferSize", .class = .maximum, .default = 268435456 },
    .{ .name = "maxVertexAttributes", .class = .maximum, .default = 16 },
    .{ .name = "maxVertexBufferArrayStride", .class = .maximum, .default = 2048 },
    .{ .name = "maxInterStageShaderVariables", .class = .maximum, .default = 16 },
    .{ .name = "maxColorAttachments", .class = .maximum, .default = 8 },
    .{ .name = "maxColorAttachmentBytesPerSample", .class = .maximum, .default = 32 },
    .{ .name = "maxComputeWorkgroupStorageSize", .class = .maximum, .default = 16384 },
    .{ .name = "maxComputeInvocationsPerWorkgroup", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeX", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeY", .class = .maximum, .default = 256 },
    .{ .name = "maxComputeWorkgroupSizeZ", .class = .maximum, .default = 64 },
    .{ .name = "maxComputeWorkgroupsPerDimension", .class = .maximum, .default = 65535 },
    .{ .name = "maxImmediateSize", .class = .maximum, .default = 0 },
};

fn FieldType(comptime name: []const u8) type {
    return @TypeOf(@field(@as(Limits, .{}), name));
}

fn clampTo(comptime name: []const u8, v: u64) FieldType(name) {
    return std.math.lossyCast(FieldType(name), v);
}

/// WebGPU's default limits.
pub fn defaultLimits() Limits {
    var l: Limits = .{};
    inline for (rows) |r| @field(l, r.name) = clampTo(r.name, r.default);
    return l;
}

/// Sets a limit to the Vulkan value the port can honour.
fn setLimit(l: *Limits, comptime name: []const u8, v: u64) void {
    @field(l, name) = clampTo(name, v);
}

/// The limits `d` offers, from its Vulkan limits. The ones Vulkan has no counterpart for keep WebGPU's default.
pub fn limitsFor(d: *const Description) Limits {
    const v = &d.limits;
    var l = defaultLimits();
    setLimit(&l, "maxTextureDimension1D", v.maxImageDimension1D);
    setLimit(&l, "maxTextureDimension2D", v.maxImageDimension2D);
    setLimit(&l, "maxTextureDimension3D", v.maxImageDimension3D);
    setLimit(&l, "maxTextureArrayLayers", v.maxImageArrayLayers);
    setLimit(&l, "maxBindGroups", @min(v.maxBoundDescriptorSets, 8));
    setLimit(&l, "maxDynamicUniformBuffersPerPipelineLayout", v.maxDescriptorSetUniformBuffersDynamic);
    setLimit(&l, "maxDynamicStorageBuffersPerPipelineLayout", v.maxDescriptorSetStorageBuffersDynamic);
    setLimit(&l, "maxSampledTexturesPerShaderStage", v.maxPerStageDescriptorSampledImages);
    setLimit(&l, "maxSamplersPerShaderStage", v.maxPerStageDescriptorSamplers);
    setLimit(&l, "maxStorageBuffersPerShaderStage", v.maxPerStageDescriptorStorageBuffers);
    setLimit(&l, "maxStorageTexturesPerShaderStage", v.maxPerStageDescriptorStorageImages);
    setLimit(&l, "maxUniformBuffersPerShaderStage", v.maxPerStageDescriptorUniformBuffers);
    setLimit(&l, "maxUniformBufferBindingSize", v.maxUniformBufferRange);
    setLimit(&l, "maxStorageBufferBindingSize", v.maxStorageBufferRange);
    // wgpu-native reports 32 on lavapipe, where Vulkan says 16.
    setLimit(&l, "minUniformBufferOffsetAlignment", @max(v.minUniformBufferOffsetAlignment, 32));
    setLimit(&l, "minStorageBufferOffsetAlignment", @max(v.minStorageBufferOffsetAlignment, 32));
    setLimit(&l, "maxVertexBuffers", v.maxVertexInputBindings);
    setLimit(&l, "maxBufferSize", d.max_buffer_size);
    setLimit(&l, "maxVertexAttributes", v.maxVertexInputAttributes);
    setLimit(&l, "maxVertexBufferArrayStride", v.maxVertexInputBindingStride);
    setLimit(&l, "maxInterStageShaderVariables", @as(u64, @min(v.maxVertexOutputComponents, v.maxFragmentInputComponents) / 4) -| 1);
    setLimit(&l, "maxColorAttachments", @min(v.maxColorAttachments, 8));
    setLimit(&l, "maxComputeWorkgroupStorageSize", v.maxComputeSharedMemorySize);
    setLimit(&l, "maxComputeInvocationsPerWorkgroup", v.maxComputeWorkGroupInvocations);
    setLimit(&l, "maxComputeWorkgroupSizeX", v.maxComputeWorkGroupSize[0]);
    setLimit(&l, "maxComputeWorkgroupSizeY", v.maxComputeWorkGroupSize[1]);
    setLimit(&l, "maxComputeWorkgroupSizeZ", v.maxComputeWorkGroupSize[2]);
    setLimit(&l, "maxComputeWorkgroupsPerDimension", @min(v.maxComputeWorkGroupCount[0], @min(v.maxComputeWorkGroupCount[1], v.maxComputeWorkGroupCount[2])));
    return l;
}

/// The first limit of `d` that falls short of WebGPU's default (a maximum below it, an alignment above it), or null. A device
/// with one is not a WebGPU adapter: the spec requires every adapter to offer at least the defaults, and the port reports and
/// enforces what Vulkan gives rather than claiming more.
pub fn unmetLimit(d: *const Description) ?[]const u8 {
    const l = limitsFor(d);
    inline for (rows) |r| {
        const have: u64 = @field(l, r.name);
        switch (r.class) {
            .maximum => if (have < r.default) return r.name,
            .alignment => if (have > r.default) return r.name,
        }
    }
    return null;
}

/// The limits a device gets when it asks for `requested` (null: all defaults) on an adapter reporting `supported`.
/// An unset limit takes the default; a maximum below the default is lifted to it, an alignment above it is lowered to it.
/// A limit better than the adapter's fails, and the error names it in `failed`.
pub fn resolveLimits(supported: *const Limits, requested: ?*const Limits, failed: *[]const u8) error{LimitUnsupported}!Limits {
    var out = defaultLimits();
    const req = requested orelse return out;
    inline for (rows) |r| {
        const want: u64 = @field(req.*, r.name);
        const unset = want == undefined_u64 or (FieldType(r.name) == u32 and want == undefined_u32);
        if (!unset) {
            const have: u64 = @field(supported.*, r.name);
            switch (r.class) {
                .maximum => {
                    if (want > have) {
                        failed.* = r.name;
                        return error.LimitUnsupported;
                    }
                    @field(out, r.name) = clampTo(r.name, @max(want, r.default));
                },
                .alignment => {
                    if (want < have) {
                        failed.* = r.name;
                        return error.LimitUnsupported;
                    }
                    @field(out, r.name) = clampTo(r.name, @min(want, r.default));
                },
            }
        }
    }
    return out;
}

// ---------------------------------------------------------------- the object

/// A physical device chosen for a `requestAdapter`. Holds a reference to its instance.
pub const Adapter = struct {
    object: object.Object,
    instance: *Instance,
    physical: vc.VkPhysicalDevice,
    desc: Description,
    features: FeatureSet,
    limits: Limits,
    /// What the device offers of each format, from `desc` (`formatsFor`).
    formats: format.Formats,

    pub const kind: object.Kind = .adapter;

    /// A new adapter (one reference) for `physical`; takes a reference to `instance`.
    pub fn create(instance: *Instance, physical: vc.VkPhysicalDevice, desc: *const Description) Allocator.Error!*Adapter {
        const self = try instance.allocator().create(Adapter);
        object.retain(instance);
        self.* = .{
            .object = .init(.adapter),
            .instance = instance,
            .physical = physical,
            .desc = desc.*,
            .features = featuresFor(desc),
            .limits = limitsFor(desc),
            .formats = formatsFor(desc),
        };
        return self;
    }

    /// Frees the adapter and drops its instance reference.
    pub fn destroy(self: *Adapter) void {
        const instance = self.instance;
        self.object.poison();
        instance.allocator().destroy(self);
        object.release(instance);
    }

    /// Whether the adapter reports the WebGPU feature `name`.
    pub fn hasFeature(self: *const Adapter, name: c.WGPUFeatureName) bool {
        return if (featureFromName(name)) |f| self.features.contains(f) else false;
    }

    /// Answers a `requestDevice`: validates the features and limits, creates the device and queues (or fires) the callback.
    pub fn requestDevice(self: *Adapter, desc: ?*const c.WGPUDeviceDescriptor, cb: c.WGPURequestDeviceCallbackInfo) c.WGPUFuture {
        const instance = self.instance;
        const future = instance.futures.make();
        const d: c.WGPUDeviceDescriptor = if (desc) |p| p.* else .{};
        var entry: events.Entry = .{ .payload = .{ .device = .{ .info = cb, .status = c.WGPURequestDeviceStatus_Error, .device = null } } };
        if (self.makeDevice(&d, &entry)) |device| {
            entry.payload.device.status = c.WGPURequestDeviceStatus_Success;
            entry.payload.device.device = object.handleOf(c.WGPUDevice, device);
        }
        instance.deliver(entry, cb.mode);
        return future;
    }

    /// The device for `d`, or null with the reason in `entry.message`.
    fn makeDevice(self: *Adapter, d: *const c.WGPUDeviceDescriptor, entry: *events.Entry) ?*Device {
        var set: FeatureSet = .empty;
        var i: usize = 0;
        while (i < d.requiredFeatureCount) : (i += 1) {
            const name = d.requiredFeatures[i];
            const f = featureFromName(name);
            if (f == null or !self.features.contains(f.?)) {
                entry.message = .print("required feature {d} is not supported by this adapter", .{name});
                return null;
            }
            set.insert(f.?);
        }
        withImplied(&set);
        var failed: []const u8 = "";
        const limits = resolveLimits(&self.limits, d.requiredLimits, &failed) catch {
            entry.message = .print("required limit {s} is better than the adapter supports", .{failed});
            return null;
        };
        return Device.create(self, d, set, limits) catch |e| {
            entry.message = .print("cannot create the device: {t}", .{e});
            return null;
        };
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn testDesc(name: []const u8, device_type: vc.VkPhysicalDeviceType) Description {
    var d: Description = .{ .device_type = device_type };
    setName(&d, name);
    return d;
}

test "a device is accepted with Vulkan 1.3, a graphics and compute queue and the six features" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(accepts(&d));
    d.api_version = vk.makeVersion(1, 4, 305);
    try testing.expect(accepts(&d));
    d.api_version = vk.makeVersion(1, 2, 0);
    try testing.expect(!accepts(&d));
    d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.queue_family = null;
    try testing.expect(!accepts(&d));
    inline for (.{ "independent_blend", "fragment_stores_and_atomics", "full_draw_index_uint32", "depth_bias_clamp", "robust_buffer_access", "uniform_buffer_standard_layout" }) |f| {
        d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
        @field(d.features, f) = false;
        try testing.expect(!accepts(&d));
    }
    d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.features.sampler_anisotropy = false; // optional
    d.features.shader_storage_image_extended_formats = false;
    d.features.shader_storage_image_write_without_format = false;
    d.features.sample_rate_shading = false;
    try testing.expect(accepts(&d));
}

test "ranking prefers discrete, integrated, virtual, CPU and low_power swaps the first two" {
    const t = [_]vc.VkPhysicalDeviceType{ vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU, vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU, vc.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU, vc.VK_PHYSICAL_DEVICE_TYPE_CPU, vc.VK_PHYSICAL_DEVICE_TYPE_OTHER };
    var prev: u8 = 0;
    for (t, 0..) |ty, i| {
        const r = rank(ty, false);
        if (i > 0) try testing.expect(r > prev);
        prev = r;
    }
    try testing.expect(rank(t[1], true) < rank(t[0], true));
    try testing.expect(rank(t[0], true) < rank(t[2], true));
}

test "select takes the best accepted device and the first of equals" {
    const descs = [_]Description{
        testDesc("cpu", vc.VK_PHYSICAL_DEVICE_TYPE_CPU),
        testDesc("igpu", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU),
        testDesc("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU),
        testDesc("dgpu2", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU),
    };
    try testing.expectEqual(@as(usize, 2), try select(&descs, .{}));
    try testing.expectEqual(@as(usize, 1), try select(&descs, .{ .low_power = true }));
    try testing.expectEqual(@as(usize, 2), try select(&descs, .{ .backend = c.WGPUBackendType_Vulkan }));
}

test "select skips unaccepted devices" {
    var old = testDesc("old", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    old.api_version = vk.makeVersion(1, 1, 0);
    const descs = [_]Description{ old, testDesc("cpu", vc.VK_PHYSICAL_DEVICE_TYPE_CPU) };
    try testing.expectEqual(@as(usize, 1), try select(&descs, .{}));
    try testing.expectError(error.NoAdapter, select(descs[0..1], .{}));
    try testing.expectError(error.NoAdapter, select(&.{}, .{}));
}

test "a forced fallback takes only a CPU device" {
    const descs = [_]Description{ testDesc("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU), testDesc("cpu", vc.VK_PHYSICAL_DEVICE_TYPE_CPU) };
    try testing.expectEqual(@as(usize, 1), try select(&descs, .{ .force_fallback = true }));
    try testing.expectError(error.NoAdapter, select(descs[0..1], .{ .force_fallback = true }));
}

test "any backend but Vulkan is unavailable" {
    const descs = [_]Description{testDesc("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)};
    try testing.expectError(error.BackendUnavailable, select(&descs, .{ .backend = c.WGPUBackendType_D3D12 }));
    try testing.expectError(error.BackendUnavailable, select(&descs, .{ .backend = c.WGPUBackendType_Metal }));
}

test "info names the device and joins driver name and info; the strings are owned" {
    var d = testDesc("llvmpipe (LLVM 19.1.7, 256 bits)", vc.VK_PHYSICAL_DEVICE_TYPE_CPU);
    d.vendor_id = 0x10005;
    d.device_id = 7;
    fixedText(&d.driver_name, "llvmpipe");
    fixedText(&d.driver_info, "Mesa 25.0");
    const info = try fillInfo(testing.allocator, &d);
    defer freeInfo(testing.allocator, info);
    try testing.expectEqualStrings("llvmpipe (LLVM 19.1.7, 256 bits)", info.device.data[0..info.device.length]);
    try testing.expectEqualStrings("llvmpipe Mesa 25.0", info.description.data[0..info.description.length]);
    try testing.expectEqual(@as(usize, 0), info.vendor.length);
    try testing.expectEqual(@as(usize, 0), info.architecture.length);
    try testing.expectEqual(@as(c.WGPUBackendType, c.WGPUBackendType_Vulkan), info.backendType);
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_CPU), info.adapterType);
    try testing.expectEqual(@as(u32, 0x10005), info.vendorID);
    try testing.expectEqual(@as(u32, 7), info.deviceID);
}

test "info without driver info uses the driver name alone, and an empty name is an empty view" {
    var d = testDesc("", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU);
    fixedText(&d.driver_name, "Intel");
    const info = try fillInfo(testing.allocator, &d);
    defer freeInfo(testing.allocator, info);
    try testing.expectEqual(@as(usize, 0), info.device.length);
    try testing.expectEqualStrings("Intel", info.description.data[0..info.description.length]);
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_IntegratedGPU), info.adapterType);
}

test "adapter types map from the Vulkan device types" {
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_DiscreteGPU), adapterType(vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_Unknown), adapterType(vc.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_Unknown), adapterType(vc.VK_PHYSICAL_DEVICE_TYPE_OTHER));
}

test "info frees what it allocated when a later allocation fails" {
    var d = testDesc("name", vc.VK_PHYSICAL_DEVICE_TYPE_CPU);
    fixedText(&d.driver_name, "drv");
    var fail_at: usize = 0;
    while (fail_at < 2) : (fail_at += 1) {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_at });
        try testing.expectError(error.OutOfMemory, fillInfo(failing.allocator(), &d));
    }
}

test "depth32float-stencil8 is reported when D32_SFLOAT_S8_UINT is a sampled depth-stencil attachment, and unknown feature names map to none" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(featuresFor(&d).contains(.depth32_float_stencil8));
    const all = d.format_props.get(vc.VK_FORMAT_D32_SFLOAT_S8_UINT);
    const lacks = [_]vc.VkFormatFeatureFlags{
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT),
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT),
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT),
        0,
    };
    for (lacks) |features| {
        d.format_props.set(vc.VK_FORMAT_D32_SFLOAT_S8_UINT, features);
        try testing.expect(!featuresFor(&d).contains(.depth32_float_stencil8));
    }
    try testing.expect(featureFromName(c.WGPUFeatureName_TimestampQuery) == Feature.timestamp_query);
    try testing.expect(featureFromName(shader_abi.wgz_feature_base + 4) == Feature.binding_arrays);
    try testing.expect(featureFromName(0xdead) == null);
}

test "float32-filterable, float32-blendable and bgra8unorm-storage follow the format capabilities of the adapter" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    const all = featuresFor(&d);
    try testing.expect(all.contains(.float32_filterable) and all.contains(.float32_blendable) and all.contains(.bgra8_unorm_storage));
    const usable: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;
    // One format short of linear filtering loses only that feature, one short of blending only the other.
    d.format_props.set(vc.VK_FORMAT_R32G32B32A32_SFLOAT, usable | vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT | vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT);
    var set = featuresFor(&d);
    try testing.expect(!set.contains(.float32_filterable) and set.contains(.float32_blendable));
    d.format_props.set(vc.VK_FORMAT_R32G32B32A32_SFLOAT, usable | vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT | vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT);
    set = featuresFor(&d);
    try testing.expect(set.contains(.float32_filterable) and !set.contains(.float32_blendable));
    d.format_props.set(vc.VK_FORMAT_B8G8R8A8_UNORM, usable | vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT);
    try testing.expect(!featuresFor(&d).contains(.bgra8_unorm_storage));
}

test "the texture format tiers follow the format table and shaderStorageImageExtendedFormats, and imply what they need" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.features.shader_storage_image_extended_formats = true;
    var set = featuresFor(&d);
    try testing.expect(set.contains(.rg11b10_ufloat_renderable) and set.contains(.texture_formats_tier1) and set.contains(.texture_formats_tier2));
    const usable: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;
    // rgba32uint that is no storage image: tier1 stays, tier2 goes
    d.format_props.set(vc.VK_FORMAT_R32G32B32A32_UINT, usable | vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT);
    set = featuresFor(&d);
    try testing.expect(set.contains(.texture_formats_tier1) and !set.contains(.texture_formats_tier2));
    // without extended storage formats in shaders, neither tier
    d.features.shader_storage_image_extended_formats = false;
    set = featuresFor(&d);
    try testing.expect(!set.contains(.texture_formats_tier1) and !set.contains(.texture_formats_tier2) and set.contains(.rg11b10_ufloat_renderable));

    var asked: FeatureSet = .initOne(.texture_formats_tier2);
    withImplied(&asked);
    try testing.expect(asked.eql(.initMany(&.{ .texture_formats_tier2, .texture_formats_tier1, .rg11b10_ufloat_renderable })));
    asked = .initOne(.texture_formats_tier1);
    withImplied(&asked);
    try testing.expect(asked.eql(.initMany(&.{ .texture_formats_tier1, .rg11b10_ufloat_renderable })));
    asked = .initOne(.timestamp_query);
    withImplied(&asked);
    try testing.expect(asked.eql(.initOne(.timestamp_query)));
}

/// Vulkan limits like lavapipe's, which clear every WebGPU default: what hand-built descriptions start with.
pub fn typicalLimits() vc.VkPhysicalDeviceLimits {
    return .{
        .maxImageDimension1D = 16384,
        .maxImageDimension2D = 16384,
        .maxImageDimension3D = 2048,
        .maxImageArrayLayers = 2048,
        .maxBoundDescriptorSets = 8,
        .maxDescriptorSetUniformBuffersDynamic = 8,
        .maxDescriptorSetStorageBuffersDynamic = 8,
        .maxPerStageDescriptorSampledImages = 1048576,
        .maxPerStageDescriptorSamplers = 1048576,
        .maxPerStageDescriptorStorageBuffers = 1048576,
        .maxPerStageDescriptorStorageImages = 1048576,
        .maxPerStageDescriptorUniformBuffers = 1048576,
        .maxUniformBufferRange = 65536,
        .maxStorageBufferRange = 134217728,
        .minUniformBufferOffsetAlignment = 16,
        .minStorageBufferOffsetAlignment = 16,
        .maxVertexInputBindings = 32,
        .maxVertexInputAttributes = 32,
        .maxVertexInputBindingStride = 2048,
        .maxVertexOutputComponents = 128,
        .maxFragmentInputComponents = 128,
        .maxColorAttachments = 8,
        .maxSamplerAnisotropy = 16,
        .maxComputeSharedMemorySize = 32768,
        .maxComputeWorkGroupInvocations = 1024,
        .maxComputeWorkGroupSize = .{ 1024, 1024, 1024 },
        .maxComputeWorkGroupCount = .{ 65535, 65535, 65535 },
        .timestampPeriod = 1.0,
        .nonCoherentAtomSize = 64,
    };
}

/// Vulkan memory like lavapipe's (one type that is everything, on one heap): what hand-built descriptions start with.
pub fn typicalMemory() vc.VkPhysicalDeviceMemoryProperties {
    var m: vc.VkPhysicalDeviceMemoryProperties = std.mem.zeroes(vc.VkPhysicalDeviceMemoryProperties);
    m.memoryTypeCount = 1;
    m.memoryTypes[0] = .{
        .propertyFlags = vc.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT | vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
            vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT | vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT,
        .heapIndex = 0,
    };
    m.memoryHeapCount = 1;
    m.memoryHeaps[0] = .{ .size = 1 << 32, .flags = vc.VK_MEMORY_HEAP_DEVICE_LOCAL_BIT };
    return m;
}

test "limits start at the WebGPU defaults" {
    const l = defaultLimits();
    try testing.expectEqual(@as(u32, 8192), l.maxTextureDimension2D);
    try testing.expectEqual(@as(u32, 4), l.maxBindGroups);
    try testing.expectEqual(@as(u64, 268435456), l.maxBufferSize);
    try testing.expectEqual(@as(u32, 256), l.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 0), l.maxImmediateSize);
}

test "limits are the Vulkan values the port can honour" {
    var d: Description = .{ .limits = typicalLimits(), .max_buffer_size = 1 << 32 };
    const l = limitsFor(&d);
    try testing.expectEqual(@as(u32, 16384), l.maxTextureDimension1D);
    try testing.expectEqual(@as(u32, 16384), l.maxTextureDimension2D);
    try testing.expectEqual(@as(u32, 2048), l.maxTextureDimension3D);
    try testing.expectEqual(@as(u32, 2048), l.maxTextureArrayLayers);
    try testing.expectEqual(@as(u32, 8), l.maxBindGroups);
    try testing.expectEqual(@as(u32, 1048576), l.maxSampledTexturesPerShaderStage);
    try testing.expectEqual(@as(u64, 65536), l.maxUniformBufferBindingSize);
    try testing.expectEqual(@as(u64, 134217728), l.maxStorageBufferBindingSize);
    try testing.expectEqual(@as(u32, 32), l.maxVertexBuffers);
    try testing.expectEqual(@as(u64, 1 << 32), l.maxBufferSize);
    try testing.expectEqual(@as(u32, 32768), l.maxComputeWorkgroupStorageSize);
    try testing.expectEqual(@as(u32, 1024), l.maxComputeInvocationsPerWorkgroup);
    try testing.expectEqual(@as(u32, 1024), l.maxComputeWorkgroupSizeZ);
    try testing.expectEqual(@as(u32, 65535), l.maxComputeWorkgroupsPerDimension);
    try testing.expectEqual(@as(u32, 8), l.maxColorAttachments);
    d.limits.maxVertexInputBindings = 4; // below the default: reported as it is, and the device is refused (see unmetLimit)
    try testing.expectEqual(@as(u32, 4), limitsFor(&d).maxVertexBuffers);
}

test "a device below a WebGPU default limit is no adapter, and says which limit" {
    var d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(unmetLimit(&d) == null);
    d.limits.maxVertexInputBindings = 4;
    try testing.expectEqualStrings("maxVertexBuffers", unmetLimit(&d).?);
    try testing.expect(!accepts(&d));
    try testing.expect(meetsRequirements(&d));
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.limits.minUniformBufferOffsetAlignment = 512; // an alignment above the default is a shortfall too
    try testing.expectEqualStrings("minUniformBufferOffsetAlignment", unmetLimit(&d).?);
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.max_buffer_size = 1 << 20;
    try testing.expectEqualStrings("maxBufferSize", unmetLimit(&d).?);
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.limits.maxImageDimension2D = 4096;
    try testing.expect(!accepts(&d));
    try testing.expectError(error.NoAdapter, select(&.{d}, .{}));
}

test "limitRejection finds a device that fails only on limits" {
    var weak = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    weak.limits.maxImageDimension2D = 4096;
    var old = testDesc("old", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    old.api_version = vk.makeVersion(1, 2, 0);
    old.limits.maxImageDimension2D = 4096;
    const r = limitRejection(&.{ old, weak }).?;
    try testing.expectEqual(@as(usize, 1), r.index);
    try testing.expectEqualStrings("maxTextureDimension2D", r.limit);
    try testing.expect(limitRejection(&.{ old, testDesc("ok", vc.VK_PHYSICAL_DEVICE_TYPE_CPU) }) == null);
}

test "offset alignments are at least 32 and inter-stage variables follow the component counts" {
    var d: Description = .{ .limits = typicalLimits() };
    var l = limitsFor(&d);
    try testing.expectEqual(@as(u32, 32), l.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 32), l.minStorageBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 31), l.maxInterStageShaderVariables);
    d.limits.minUniformBufferOffsetAlignment = 256;
    d.limits.minStorageBufferOffsetAlignment = 64;
    d.limits.maxFragmentInputComponents = 96; // the smaller of the two counts
    l = limitsFor(&d);
    try testing.expectEqual(@as(u32, 256), l.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 64), l.minStorageBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 23), l.maxInterStageShaderVariables);
}

test "maxBindGroups is capped at 8 and the dispatch limit is the smallest axis" {
    var d: Description = .{ .limits = typicalLimits() };
    d.limits.maxBoundDescriptorSets = 32;
    d.limits.maxComputeWorkGroupCount = .{ 65535, 1000000, 70000 };
    d.limits.maxColorAttachments = 16;
    const l = limitsFor(&d);
    try testing.expectEqual(@as(u32, 8), l.maxBindGroups);
    try testing.expectEqual(@as(u32, 65535), l.maxComputeWorkgroupsPerDimension);
    try testing.expectEqual(@as(u32, 8), l.maxColorAttachments);
}

test "resolving no requested limits gives the defaults" {
    const d: Description = .{ .limits = typicalLimits() };
    const supported = limitsFor(&d);
    var failed: []const u8 = "";
    const got = try resolveLimits(&supported, null, &failed);
    try testing.expectEqual(defaultLimits(), got);
}

test "unset requested limits take the default and set ones within the adapter's are kept" {
    const d: Description = .{ .limits = typicalLimits() };
    const supported = limitsFor(&d);
    var req: Limits = .{};
    inline for (rows) |r| @field(req, r.name) = if (FieldType(r.name) == u64) undefined_u64 else undefined_u32;
    var failed: []const u8 = "";
    try testing.expectEqual(defaultLimits(), try resolveLimits(&supported, &req, &failed));
    req.maxTextureDimension2D = 16384;
    req.maxBufferSize = 1 << 20; // below the default: lifted to it
    req.minUniformBufferOffsetAlignment = 512; // worse than the default: lowered to it
    req.minStorageBufferOffsetAlignment = 64;
    const got = try resolveLimits(&supported, &req, &failed);
    try testing.expectEqual(@as(u32, 16384), got.maxTextureDimension2D);
    try testing.expectEqual(@as(u64, 268435456), got.maxBufferSize);
    try testing.expectEqual(@as(u32, 256), got.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 64), got.minStorageBufferOffsetAlignment);
}

test "a requested limit better than the adapter's is refused by name" {
    const d: Description = .{ .limits = typicalLimits() };
    const supported = limitsFor(&d);
    var req: Limits = .{};
    inline for (rows) |r| @field(req, r.name) = if (FieldType(r.name) == u64) undefined_u64 else undefined_u32;
    var failed: []const u8 = "";
    req.maxTextureDimension2D = 1 << 20;
    try testing.expectError(error.LimitUnsupported, resolveLimits(&supported, &req, &failed));
    try testing.expectEqualStrings("maxTextureDimension2D", failed);
    req.maxTextureDimension2D = undefined_u32;
    req.minUniformBufferOffsetAlignment = 16; // better than the 32 the port reports
    try testing.expectError(error.LimitUnsupported, resolveLimits(&supported, &req, &failed));
    try testing.expectEqualStrings("minUniformBufferOffsetAlignment", failed);
    req.minUniformBufferOffsetAlignment = undefined_u32;
    req.maxBufferSize = std.math.maxInt(u64) - 1;
    try testing.expectError(error.LimitUnsupported, resolveLimits(&supported, &req, &failed));
    try testing.expectEqualStrings("maxBufferSize", failed);
}

test "extension lists are searched by exact name" {
    var list: [2]vc.VkExtensionProperties = .{ .{}, .{} };
    @memcpy(list[0].extensionName[0.."VK_KHR_surface".len], "VK_KHR_surface");
    @memcpy(list[1].extensionName[0.."VK_KHR_swapchain".len], "VK_KHR_swapchain");
    try testing.expect(hasExtension(&list, "VK_KHR_swapchain"));
    try testing.expect(!hasExtension(list[0..1], "VK_KHR_swapchain"));
    try testing.expect(!hasExtension(&list, "VK_KHR_swap"));
}
