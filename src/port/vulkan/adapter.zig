//! Vulkan's half of an adapter (`docs/design/d3d12-backend.md`, "Core and backends"): what the port reads from a physical device
//! (`Description`), whether it can run on one, and the neutral answers the core works with: the candidate selection ranks, the
//! identity `wgpuAdapterGetInfo` reports, and the features, limits and format capabilities it offers. Everything but `describe`
//! is a pure function of a `Description`, so the tests need no Vulkan.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const vk = @import("../vk.zig");
const adapter_mod = @import("../adapter.zig");
const format = @import("../format.zig");
const shader = @import("../shader.zig");
const vk_format = @import("format.zig");
const vk_instance = @import("instance.zig");
const vk_surface = @import("surface.zig");
const surface = @import("../surface.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const FeatureSet = adapter_mod.FeatureSet;
const Limits = adapter_mod.Limits;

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

// ---------------------------------------------------------------- what the core asks

/// Whether the port can run on `d`: Vulkan 1.3, a graphics and compute queue family, the features wgz's pipelines need, and at
/// least WebGPU's default limits (see `adapter.shortfall`).
pub fn accepts(d: *const Description) bool {
    return meetsRequirements(d) and adapter_mod.shortfall(&limitsFor(d)) == null;
}

/// Everything `accepts` asks except the limits.
pub fn meetsRequirements(d: *const Description) bool {
    return d.api_version >= vk.required_version and d.queue_family != null and
        d.features.independent_blend and d.features.fragment_stores_and_atomics and
        d.features.full_draw_index_uint32 and d.features.depth_bias_clamp and
        d.features.robust_buffer_access and d.features.uniform_buffer_standard_layout;
}

/// The neutral kind of a Vulkan device type.
pub fn deviceType(t: vc.VkPhysicalDeviceType) adapter_mod.DeviceType {
    return switch (t) {
        vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU => .discrete,
        vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU => .integrated,
        vc.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU => .virtual,
        vc.VK_PHYSICAL_DEVICE_TYPE_CPU => .cpu,
        else => .other,
    };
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

/// The limits `d` offers, from its Vulkan limits. The ones Vulkan has no counterpart for keep WebGPU's default.
pub fn limitsFor(d: *const Description) Limits {
    const v = &d.limits;
    var l = adapter_mod.defaultLimits();
    const set = adapter_mod.setLimit;
    set(&l, "maxTextureDimension1D", v.maxImageDimension1D);
    set(&l, "maxTextureDimension2D", v.maxImageDimension2D);
    set(&l, "maxTextureDimension3D", v.maxImageDimension3D);
    set(&l, "maxTextureArrayLayers", v.maxImageArrayLayers);
    set(&l, "maxBindGroups", @min(v.maxBoundDescriptorSets, 8));
    set(&l, "maxDynamicUniformBuffersPerPipelineLayout", v.maxDescriptorSetUniformBuffersDynamic);
    set(&l, "maxDynamicStorageBuffersPerPipelineLayout", v.maxDescriptorSetStorageBuffersDynamic);
    set(&l, "maxSampledTexturesPerShaderStage", v.maxPerStageDescriptorSampledImages);
    set(&l, "maxSamplersPerShaderStage", v.maxPerStageDescriptorSamplers);
    set(&l, "maxStorageBuffersPerShaderStage", v.maxPerStageDescriptorStorageBuffers);
    set(&l, "maxStorageTexturesPerShaderStage", v.maxPerStageDescriptorStorageImages);
    set(&l, "maxUniformBuffersPerShaderStage", v.maxPerStageDescriptorUniformBuffers);
    set(&l, "maxUniformBufferBindingSize", v.maxUniformBufferRange);
    set(&l, "maxStorageBufferBindingSize", v.maxStorageBufferRange);
    // wgpu-native reports 32 on lavapipe, where Vulkan says 16.
    set(&l, "minUniformBufferOffsetAlignment", @max(v.minUniformBufferOffsetAlignment, 32));
    set(&l, "minStorageBufferOffsetAlignment", @max(v.minStorageBufferOffsetAlignment, 32));
    set(&l, "maxVertexBuffers", v.maxVertexInputBindings);
    set(&l, "maxBufferSize", d.max_buffer_size);
    set(&l, "maxVertexAttributes", v.maxVertexInputAttributes);
    set(&l, "maxVertexBufferArrayStride", v.maxVertexInputBindingStride);
    set(&l, "maxInterStageShaderVariables", @as(u64, @min(v.maxVertexOutputComponents, v.maxFragmentInputComponents) / 4) -| 1);
    set(&l, "maxColorAttachments", @min(v.maxColorAttachments, 8));
    set(&l, "maxComputeWorkgroupStorageSize", v.maxComputeSharedMemorySize);
    set(&l, "maxComputeInvocationsPerWorkgroup", v.maxComputeWorkGroupInvocations);
    set(&l, "maxComputeWorkgroupSizeX", v.maxComputeWorkGroupSize[0]);
    set(&l, "maxComputeWorkgroupSizeY", v.maxComputeWorkGroupSize[1]);
    set(&l, "maxComputeWorkgroupSizeZ", v.maxComputeWorkGroupSize[2]);
    set(&l, "maxComputeWorkgroupsPerDimension", @min(v.maxComputeWorkGroupCount[0], @min(v.maxComputeWorkGroupCount[1], v.maxComputeWorkGroupCount[2])));
    return l;
}

/// The name of the first feature a module that needs `needs` (its SPIR-V capabilities) lacks among `have`, or null. Pipeline
/// creation stops on one in every build: SPIR-V using a feature the Vulkan device was not created with is undefined behaviour.
pub fn lacks(have: Features, needs: shader.Needs) ?[]const u8 {
    if (needs.extended_formats and !have.shader_storage_image_extended_formats) return "shaderStorageImageExtendedFormats";
    if (needs.write_without_format and !have.shader_storage_image_write_without_format) return "shaderStorageImageWriteWithoutFormat";
    if (needs.sample_rate_shading and !have.sample_rate_shading) return "sampleRateShading";
    return null;
}

/// A physical device: the instance it was enumerated from, its handle and what the port read from it.
pub const Adapter = struct {
    instance: *const vk_instance.Instance,
    physical: vc.VkPhysicalDevice,
    desc: Description,

    /// What adapter selection weighs.
    pub fn candidate(self: *const Adapter) adapter_mod.Candidate {
        return .{
            .name = self.desc.name(),
            .device_type = deviceType(self.desc.device_type),
            .backend = c.WGPUBackendType_Vulkan,
            .meets_requirements = meetsRequirements(&self.desc),
            .unmet_limit = adapter_mod.shortfall(&limitsFor(&self.desc)),
        };
    }

    /// What `wgpuAdapterGetInfo` reports: the device name, the driver name and info.
    pub fn identity(self: *const Adapter) adapter_mod.Identity {
        return .{
            .name = self.desc.name(),
            .driver = std.mem.sliceTo(&self.desc.driver_name, 0),
            .driver_info = std.mem.sliceTo(&self.desc.driver_info, 0),
            .backend = c.WGPUBackendType_Vulkan,
            .device_type = deviceType(self.desc.device_type),
            .vendor_id = self.desc.vendor_id,
            .device_id = self.desc.device_id,
        };
    }

    /// The features it reports (`featuresFor`).
    pub fn features(self: *const Adapter) FeatureSet {
        return featuresFor(&self.desc);
    }

    /// The limits it offers (`limitsFor`).
    pub fn limits(self: *const Adapter) Limits {
        return limitsFor(&self.desc);
    }

    /// What it offers of each format (`formatsFor`).
    pub fn formats(self: *const Adapter) format.Formats {
        return formatsFor(&self.desc);
    }

    /// Nanoseconds per timestamp tick.
    pub fn timestampPeriod(self: *const Adapter) f32 {
        return self.desc.limits.timestampPeriod;
    }

    /// The first feature a module that needs `needs` lacks on this device (`lacks`), or null.
    pub fn shaderLacks(self: *const Adapter, needs: shader.Needs) ?[]const u8 {
        return lacks(self.desc.features, needs);
    }

    /// `VK_KHR_swapchain` when the device lacks it and so cannot present, else null.
    pub fn presentLack(self: *const Adapter) ?[]const u8 {
        return if (self.desc.has_swapchain) null else "VK_KHR_swapchain";
    }

    /// What `target` offers this adapter (`vk_surface.query`).
    pub fn surfaceCaps(self: *const Adapter, target: vk_surface.Target) ?surface.Caps {
        return vk_surface.query(self.instance, self, target);
    }

    /// The size of `target`'s window now (`vk_surface.currentExtent`).
    pub fn currentExtent(self: *const Adapter, target: vk_surface.Target) surface.Now {
        return vk_surface.currentExtent(self.instance, self, target);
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

test "adapter types map from the Vulkan device types" {
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_DiscreteGPU), adapter_mod.adapterType(deviceType(vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_IntegratedGPU), adapter_mod.adapterType(deviceType(vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU)));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_CPU), adapter_mod.adapterType(deviceType(vc.VK_PHYSICAL_DEVICE_TYPE_CPU)));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_Unknown), adapter_mod.adapterType(deviceType(vc.VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU)));
    try testing.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_Unknown), adapter_mod.adapterType(deviceType(vc.VK_PHYSICAL_DEVICE_TYPE_OTHER)));
}

test "a candidate and an identity carry what selection and the info read" {
    var a: Adapter = .{ .instance = undefined, .physical = null, .desc = testDesc("llvmpipe", vc.VK_PHYSICAL_DEVICE_TYPE_CPU) };
    a.desc.vendor_id = 0x10005;
    a.desc.device_id = 7;
    fixedText(&a.desc.driver_name, "llvmpipe");
    fixedText(&a.desc.driver_info, "Mesa 25.0");
    const cand = a.candidate();
    try testing.expectEqualStrings("llvmpipe", cand.name);
    try testing.expectEqual(adapter_mod.DeviceType.cpu, cand.device_type);
    try testing.expect(cand.meets_requirements and cand.unmet_limit == null and cand.accepted());
    a.desc.limits.maxImageDimension2D = 4096;
    try testing.expectEqualStrings("maxTextureDimension2D", a.candidate().unmet_limit.?);
    const id = a.identity();
    try testing.expectEqualStrings("llvmpipe", id.name);
    try testing.expectEqualStrings("llvmpipe", id.driver);
    try testing.expectEqualStrings("Mesa 25.0", id.driver_info);
    try testing.expectEqual(@as(c.WGPUBackendType, c.WGPUBackendType_Vulkan), id.backend);
    try testing.expectEqual(@as(u32, 0x10005), id.vendor_id);
    try testing.expectEqual(@as(u32, 7), id.device_id);
}

test "depth32float-stencil8 is reported when D32_SFLOAT_S8_UINT is a sampled depth-stencil attachment, and unknown feature names map to none" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(featuresFor(&d).contains(.depth32_float_stencil8));
    const all = d.format_props.get(vc.VK_FORMAT_D32_SFLOAT_S8_UINT);
    const without = [_]vc.VkFormatFeatureFlags{
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT),
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT),
        all & ~@as(vc.VkFormatFeatureFlags, vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT),
        0,
    };
    for (without) |features| {
        d.format_props.set(vc.VK_FORMAT_D32_SFLOAT_S8_UINT, features);
        try testing.expect(!featuresFor(&d).contains(.depth32_float_stencil8));
    }
    try testing.expect(adapter_mod.featureFromName(c.WGPUFeatureName_TimestampQuery) == adapter_mod.Feature.timestamp_query);
    try testing.expect(adapter_mod.featureFromName(@import("shader_abi").wgz_feature_base + 4) == adapter_mod.Feature.binding_arrays);
    try testing.expect(adapter_mod.featureFromName(0xdead) == null);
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
    adapter_mod.withImplied(&asked);
    try testing.expect(asked.eql(.initMany(&.{ .texture_formats_tier2, .texture_formats_tier1, .rg11b10_ufloat_renderable })));
    asked = .initOne(.texture_formats_tier1);
    adapter_mod.withImplied(&asked);
    try testing.expect(asked.eql(.initMany(&.{ .texture_formats_tier1, .rg11b10_ufloat_renderable })));
    asked = .initOne(.timestamp_query);
    adapter_mod.withImplied(&asked);
    try testing.expect(asked.eql(.initOne(.timestamp_query)));
}

test "needs name the first feature a device lacks" {
    const all: shader.Needs = .{ .extended_formats = true, .write_without_format = true, .sample_rate_shading = true };
    var have: Features = .{ .shader_storage_image_extended_formats = true, .shader_storage_image_write_without_format = true, .sample_rate_shading = true };
    try testing.expect(lacks(have, all) == null);
    have.sample_rate_shading = false;
    try testing.expectEqualStrings("sampleRateShading", lacks(have, all).?);
    try testing.expect(lacks(.{}, .{}) == null);
    have.shader_storage_image_write_without_format = false;
    try testing.expectEqualStrings("shaderStorageImageWriteWithoutFormat", lacks(have, all).?);
    have.shader_storage_image_extended_formats = false;
    try testing.expectEqualStrings("shaderStorageImageExtendedFormats", lacks(have, all).?);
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
    d.limits.maxVertexInputBindings = 4; // below the default: reported as it is, and the device is refused (see shortfall)
    try testing.expectEqual(@as(u32, 4), limitsFor(&d).maxVertexBuffers);
}

test "a device below a WebGPU default limit is no adapter, and says which limit" {
    var d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(adapter_mod.shortfall(&limitsFor(&d)) == null);
    d.limits.maxVertexInputBindings = 4;
    try testing.expectEqualStrings("maxVertexBuffers", adapter_mod.shortfall(&limitsFor(&d)).?);
    try testing.expect(!accepts(&d));
    try testing.expect(meetsRequirements(&d));
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.limits.minUniformBufferOffsetAlignment = 512; // an alignment above the default is a shortfall too
    try testing.expectEqualStrings("minUniformBufferOffsetAlignment", adapter_mod.shortfall(&limitsFor(&d)).?);
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.max_buffer_size = 1 << 20;
    try testing.expectEqualStrings("maxBufferSize", adapter_mod.shortfall(&limitsFor(&d)).?);
    d = testDesc("weak", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.limits.maxImageDimension2D = 4096;
    try testing.expect(!accepts(&d));
    const a: Adapter = .{ .instance = undefined, .physical = null, .desc = d };
    try testing.expectError(error.NoAdapter, adapter_mod.select(&[_]Adapter{a}, .{}));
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
    const got = try adapter_mod.resolveLimits(&supported, null, &failed);
    try testing.expectEqual(adapter_mod.defaultLimits(), got);
}

test "unset requested limits take the default and set ones within the adapter's are kept" {
    const d: Description = .{ .limits = typicalLimits() };
    const supported = limitsFor(&d);
    var req = adapter_mod.unsetLimits();
    var failed: []const u8 = "";
    try testing.expectEqual(adapter_mod.defaultLimits(), try adapter_mod.resolveLimits(&supported, &req, &failed));
    req.maxTextureDimension2D = 16384;
    req.maxBufferSize = 1 << 20; // below the default: lifted to it
    req.minUniformBufferOffsetAlignment = 512; // worse than the default: lowered to it
    req.minStorageBufferOffsetAlignment = 64;
    const got = try adapter_mod.resolveLimits(&supported, &req, &failed);
    try testing.expectEqual(@as(u32, 16384), got.maxTextureDimension2D);
    try testing.expectEqual(@as(u64, 268435456), got.maxBufferSize);
    try testing.expectEqual(@as(u32, 256), got.minUniformBufferOffsetAlignment);
    try testing.expectEqual(@as(u32, 64), got.minStorageBufferOffsetAlignment);
}

test "a requested limit better than the adapter's is refused by name" {
    const d: Description = .{ .limits = typicalLimits() };
    const supported = limitsFor(&d);
    var req = adapter_mod.unsetLimits();
    var failed: []const u8 = "";
    req.maxTextureDimension2D = 1 << 20;
    try testing.expectError(error.LimitUnsupported, adapter_mod.resolveLimits(&supported, &req, &failed));
    try testing.expectEqualStrings("maxTextureDimension2D", failed);
    req.maxTextureDimension2D = std.math.maxInt(u32);
    req.minUniformBufferOffsetAlignment = 16; // better than the 32 the port reports
    try testing.expectError(error.LimitUnsupported, adapter_mod.resolveLimits(&supported, &req, &failed));
    try testing.expectEqualStrings("minUniformBufferOffsetAlignment", failed);
    req.minUniformBufferOffsetAlignment = std.math.maxInt(u32);
    req.maxBufferSize = std.math.maxInt(u64) - 1;
    try testing.expectError(error.LimitUnsupported, adapter_mod.resolveLimits(&supported, &req, &failed));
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
