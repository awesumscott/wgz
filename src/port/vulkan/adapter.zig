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
const layout = @import("../layout.zig");
const shader = @import("../shader.zig");
const abi = @import("shader_abi");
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
/// enables them without asking. Below Vulkan 1.2 there is no `uniform_buffer_standard_layout`: it stays false.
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
    /// `indirect_first_instance`: an indirect draw may start at another instance than 0.
    draw_indirect_first_instance: bool = false,
    /// `multi_draw_indirect`: an indirect draw of more than one record.
    multi_draw_indirect: bool = false,
    /// `VkPhysicalDeviceVulkan12Features.drawIndirectCount`, for `multi_draw_indirect_count`; below Vulkan 1.2 it stays false.
    draw_indirect_count: bool = false,
    /// `VkPhysicalDeviceVulkan12Features.shaderSampledImageArrayNonUniformIndexing`, for `binding_arrays`.
    sampled_image_array_non_uniform_indexing: bool = false,
    /// `VkPhysicalDeviceRobustness2FeaturesEXT.nullDescriptor` (`VK_EXT_robustness2`), for `binding_arrays`: an unbound element
    /// of a binding array is a null descriptor, which reads zero.
    null_descriptor: bool = false,
    /// `depthClamp`, for `depth_clip_control`: a pipeline whose depth is clamped is not clipped against the depth planes.
    depth_clamp: bool = false,
    /// `shaderClipDistance`, for `clip_distances`.
    shader_clip_distance: bool = false,
    /// `dualSrcBlend`, for `dual_source_blending`.
    dual_src_blend: bool = false,
    /// `shaderFloat16`, for `shader_f16`: `VkPhysicalDeviceVulkan12Features`'s, or below Vulkan 1.2 that of
    /// `VK_KHR_shader_float16_int8` (false without the extension).
    shader_float16: bool = false,
    /// `storageBuffer16BitAccess`, `uniformAndStorageBuffer16BitAccess` and `storageInputOutput16`
    /// (`VkPhysicalDevice16BitStorageFeatures`, core in Vulkan 1.1). The first two are for `shader_f16`: f16 in storage and
    /// uniform buffers. An f16 at a location goes through f32, so `storageInputOutput16` is read but neither needed nor enabled.
    storage_buffer_16bit_access: bool = false,
    uniform_and_storage_buffer_16bit_access: bool = false,
    storage_input_output_16: bool = false,
    /// `shaderInt64`, for `shader_int64`.
    shader_int64: bool = false,
    /// `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics`, for `shader_int64_atomics`: `VkPhysicalDeviceVulkan12Features`'s,
    /// or below Vulkan 1.2 those of `VK_KHR_shader_atomic_int64` (false without the extension).
    shader_buffer_int64_atomics: bool = false,
    shader_shared_int64_atomics: bool = false,
    /// `shaderSubgroupExtendedTypes`, for `subgroups` beside `shader_f16`: a subgroup operation on an `f16` (Vulkan 1.2's, or below
    /// 1.2 that of `VK_KHR_shader_subgroup_extended_types`; false without the extension).
    shader_subgroup_extended_types: bool = false,
};

/// What `VkPhysicalDeviceSubgroupProperties` (core in Vulkan 1.1) says of a device's subgroups, for `subgroups`.
pub const Subgroup = struct {
    /// `subgroupSize`.
    size: u32 = 32,
    /// `VkPhysicalDeviceVulkan13Properties`' `minSubgroupSize` and `maxSubgroupSize` (subgroup size control); 0 where the device
    /// has none (below Vulkan 1.3), when `size` is both.
    min_size: u32 = 0,
    max_size: u32 = 0,
    /// `supportedStages`: the shader stages a subgroup operation may run in.
    stages: vc.VkShaderStageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT,
    /// `supportedOperations`.
    operations: vc.VkSubgroupFeatureFlags = needed_operations,
    /// `quadOperationsInAllStages`: the quad operations run in compute shaders too, not only in fragment ones.
    quad_in_all_stages: bool = true,

    /// The stages `subgroups` needs: WGSL has the operations in compute and fragment shaders.
    pub const needed_stages: vc.VkShaderStageFlags = vc.VK_SHADER_STAGE_COMPUTE_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT;
    /// The operations WGSL's subgroup and quad functions need (the clustered ones it has no use for).
    pub const needed_operations: vc.VkSubgroupFeatureFlags = vc.VK_SUBGROUP_FEATURE_BASIC_BIT | vc.VK_SUBGROUP_FEATURE_VOTE_BIT | vc.VK_SUBGROUP_FEATURE_ARITHMETIC_BIT |
        vc.VK_SUBGROUP_FEATURE_BALLOT_BIT | vc.VK_SUBGROUP_FEATURE_SHUFFLE_BIT | vc.VK_SUBGROUP_FEATURE_SHUFFLE_RELATIVE_BIT | vc.VK_SUBGROUP_FEATURE_QUAD_BIT;

    /// The smallest subgroup the device runs: Vulkan 1.3's `minSubgroupSize`, else `subgroupSize`.
    pub fn smallest(g: Subgroup) u32 {
        return if (g.min_size != 0) g.min_size else g.size;
    }

    /// The largest subgroup the device runs: Vulkan 1.3's `maxSubgroupSize`, else `subgroupSize`.
    pub fn largest(g: Subgroup) u32 {
        return if (g.max_size != 0) g.max_size else g.size;
    }

    /// Whether a device with these properties runs every operation of WGSL's `subgroups` in the stages it names.
    pub fn complete(g: Subgroup) bool {
        return g.stages & needed_stages == needed_stages and g.operations & needed_operations == needed_operations and g.quad_in_all_stages;
    }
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
    /// `driverVersion` (4 bytes, little-endian) and `pipelineCacheUUID` (16): what the driver says a pipeline cache of its own
    /// depends on, the bytes the adapter's identity carries for the cache's header.
    cache_key: [4 + vc.VK_UUID_SIZE]u8 = @splat(0),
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
        .draw_indirect_first_instance = true,
        .multi_draw_indirect = true,
        .draw_indirect_count = true,
        .sampled_image_array_non_uniform_indexing = true,
        .null_descriptor = true,
        .depth_clamp = true,
        .shader_clip_distance = true,
        .dual_src_blend = true,
        .shader_float16 = true,
        .storage_buffer_16bit_access = true,
        .uniform_and_storage_buffer_16bit_access = true,
        .storage_input_output_16 = true,
        .shader_int64 = true,
        .shader_buffer_int64_atomics = true,
        .shader_shared_int64_atomics = true,
        .shader_subgroup_extended_types = true,
    },
    limits: vc.VkPhysicalDeviceLimits = typicalLimits(),
    /// Its subgroup properties.
    subgroup: Subgroup = .{},
    /// The memory types and heaps.
    memory: vc.VkPhysicalDeviceMemoryProperties = typicalMemory(),
    /// `VkPhysicalDeviceMaintenance4Properties.maxBufferSize`; below Vulkan 1.3, the largest memory heap.
    max_buffer_size: u64 = 1 << 32,
    /// The Android API level the device runs (`ro.build.version.sdk`); null off Android, where there is no floor to judge.
    android_api: ?u32 = null,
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

/// The extension that has `shaderFloat16` below Vulkan 1.2 (core from 1.2).
pub const shader_float16_int8 = "VK_KHR_shader_float16_int8";

/// The extension that has the 64-bit integer atomics below Vulkan 1.2 (core from 1.2).
pub const shader_atomic_int64 = "VK_KHR_shader_atomic_int64";

/// The extension that has `shaderSubgroupExtendedTypes` below Vulkan 1.2 (core from 1.2).
pub const shader_subgroup_extended_types = "VK_KHR_shader_subgroup_extended_types";

/// Reads `physical` through the instance's entry points. Allocates only temporarily, from `gpa`.
pub fn describe(gpa: Allocator, fns: *const vk.InstanceFns, physical: vc.VkPhysicalDevice) (vk.Error || Allocator.Error)!Description {
    var d: Description = .{};
    if (comptime builtin.target.abi.isAndroid()) d.android_api = androidApiLevel();

    // A structure of a later Vulkan than the device's may not be chained, so the version is read first.
    var props: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2 };
    fns.vkGetPhysicalDeviceProperties2.?(physical, &props);
    const api = props.properties.apiVersion;
    const v12 = api >= vk.makeVersion(1, 2, 0);
    const v13 = api >= vk.required_version;
    var v12p: vc.VkPhysicalDeviceVulkan12Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_PROPERTIES };
    var m4: vc.VkPhysicalDeviceMaintenance4Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES, .pNext = &v12p };
    var drv: vc.VkPhysicalDeviceDriverProperties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES, .pNext = if (v13) &m4 else &v12p };
    if (v12) {
        props.pNext = &drv;
        fns.vkGetPhysicalDeviceProperties2.?(physical, &props);
    }
    d.api_version = api;
    d.device_type = props.properties.deviceType;
    d.vendor_id = props.properties.vendorID;
    d.device_id = props.properties.deviceID;
    d.device_name = props.properties.deviceName;
    d.driver_name = drv.driverName;
    d.driver_info = drv.driverInfo;
    std.mem.writeInt(u32, d.cache_key[0..4], props.properties.driverVersion, .little);
    d.cache_key[4..].* = props.properties.pipelineCacheUUID;
    d.limits = props.properties.limits;
    // Subgroup operations are Vulkan 1.1's: the properties are read the same way on every device.
    var sg: vc.VkPhysicalDeviceSubgroupProperties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SUBGROUP_PROPERTIES };
    var with_sg: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &sg };
    fns.vkGetPhysicalDeviceProperties2.?(physical, &with_sg);
    d.subgroup = .{ .size = sg.subgroupSize, .stages = sg.supportedStages, .operations = sg.supportedOperations, .quad_in_all_stages = sg.quadOperationsInAllStages != 0 };
    if (v13) {
        var v13p: vc.VkPhysicalDeviceVulkan13Properties = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_PROPERTIES };
        var with_v13: vc.VkPhysicalDeviceProperties2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, .pNext = &v13p };
        fns.vkGetPhysicalDeviceProperties2.?(physical, &with_v13);
        d.subgroup.min_size = v13p.minSubgroupSize;
        d.subgroup.max_size = v13p.maxSubgroupSize;
    }
    // Before 1.2 nothing says which counts an integer color attachment has, so it is taken to have one sample.
    d.sample_counts = .of(&props.properties.limits, if (v12) v12p.framebufferIntegerColorSampleCounts else vc.VK_SAMPLE_COUNT_1_BIT);
    fns.vkGetPhysicalDeviceMemoryProperties.?(physical, &d.memory);
    d.max_buffer_size = if (v13) m4.maxBufferSize else largestHeap(&d.memory);
    d.format_props = vk_format.Props.query(fns, physical);

    // The 16-bit storage features are core in Vulkan 1.1, so read the same way on every device.
    var v12f: vc.VkPhysicalDeviceVulkan12Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES };
    var s16: vc.VkPhysicalDevice16BitStorageFeatures = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_16BIT_STORAGE_FEATURES, .pNext = if (v12) &v12f else null };
    var feats: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &s16 };
    fns.vkGetPhysicalDeviceFeatures2.?(physical, &feats);
    d.features = .{
        .independent_blend = feats.features.independentBlend != 0,
        .fragment_stores_and_atomics = feats.features.fragmentStoresAndAtomics != 0,
        .full_draw_index_uint32 = feats.features.fullDrawIndexUint32 != 0,
        .depth_bias_clamp = feats.features.depthBiasClamp != 0,
        .robust_buffer_access = feats.features.robustBufferAccess != 0,
        .uniform_buffer_standard_layout = v12f.uniformBufferStandardLayout != 0,
        .sampler_anisotropy = feats.features.samplerAnisotropy != 0,
        .shader_storage_image_extended_formats = feats.features.shaderStorageImageExtendedFormats != 0,
        .shader_storage_image_write_without_format = feats.features.shaderStorageImageWriteWithoutFormat != 0,
        .sample_rate_shading = feats.features.sampleRateShading != 0,
        .draw_indirect_first_instance = feats.features.drawIndirectFirstInstance != 0,
        .multi_draw_indirect = feats.features.multiDrawIndirect != 0,
        .draw_indirect_count = v12f.drawIndirectCount != 0,
        .sampled_image_array_non_uniform_indexing = v12f.shaderSampledImageArrayNonUniformIndexing != 0,
        .depth_clamp = feats.features.depthClamp != 0,
        .shader_clip_distance = feats.features.shaderClipDistance != 0,
        .dual_src_blend = feats.features.dualSrcBlend != 0,
        .shader_float16 = v12f.shaderFloat16 != 0,
        .storage_buffer_16bit_access = s16.storageBuffer16BitAccess != 0,
        .uniform_and_storage_buffer_16bit_access = s16.uniformAndStorageBuffer16BitAccess != 0,
        .storage_input_output_16 = s16.storageInputOutput16 != 0,
        .shader_int64 = feats.features.shaderInt64 != 0,
        .shader_buffer_int64_atomics = v12f.shaderBufferInt64Atomics != 0,
        .shader_shared_int64_atomics = v12f.shaderSharedInt64Atomics != 0,
        .shader_subgroup_extended_types = v12f.shaderSubgroupExtendedTypes != 0,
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
    // `nullDescriptor` is read only from a device that has its extension.
    if (v12 and hasExtension(exts[0..ext_count], "VK_EXT_robustness2")) {
        var r2: vc.VkPhysicalDeviceRobustness2FeaturesEXT = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_ROBUSTNESS_2_FEATURES_EXT };
        var with_r2: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &r2 };
        fns.vkGetPhysicalDeviceFeatures2.?(physical, &with_r2);
        d.features.null_descriptor = r2.nullDescriptor != 0;
    }
    // Below Vulkan 1.2 `shaderFloat16` is the extension's, read only from a device that has it.
    if (!v12 and hasExtension(exts[0..ext_count], shader_float16_int8)) {
        var f16i8: vc.VkPhysicalDeviceShaderFloat16Int8Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_FLOAT16_INT8_FEATURES };
        var with_f16: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &f16i8 };
        fns.vkGetPhysicalDeviceFeatures2.?(physical, &with_f16);
        d.features.shader_float16 = f16i8.shaderFloat16 != 0;
    }
    // Below Vulkan 1.2 the 64-bit atomics are the extension's, read only from a device that has it.
    if (!v12 and hasExtension(exts[0..ext_count], shader_atomic_int64)) {
        var a64: vc.VkPhysicalDeviceShaderAtomicInt64Features = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_ATOMIC_INT64_FEATURES };
        var with_a64: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &a64 };
        fns.vkGetPhysicalDeviceFeatures2.?(physical, &with_a64);
        d.features.shader_buffer_int64_atomics = a64.shaderBufferInt64Atomics != 0;
        d.features.shader_shared_int64_atomics = a64.shaderSharedInt64Atomics != 0;
    }
    // Likewise `shaderSubgroupExtendedTypes`.
    if (!v12 and hasExtension(exts[0..ext_count], shader_subgroup_extended_types)) {
        var ext_types: vc.VkPhysicalDeviceShaderSubgroupExtendedTypesFeatures = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_SHADER_SUBGROUP_EXTENDED_TYPES_FEATURES };
        var with_types: vc.VkPhysicalDeviceFeatures2 = .{ .sType = vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_FEATURES_2, .pNext = &ext_types };
        fns.vkGetPhysicalDeviceFeatures2.?(physical, &with_types);
        d.features.shader_subgroup_extended_types = ext_types.shaderSubgroupExtendedTypes != 0;
    }
    return d;
}

/// The size of the largest heap of `memory`: the largest buffer a device without `maintenance4` is taken to allow.
pub fn largestHeap(memory: *const vc.VkPhysicalDeviceMemoryProperties) u64 {
    var largest: u64 = 0;
    for (memory.memoryHeaps[0..memory.memoryHeapCount]) |h| largest = @max(largest, h.size);
    return largest;
}

/// `__system_property_get` (bionic): copies the property's value into `value` (`PROP_VALUE_MAX`, 92 bytes) and returns its length.
extern "c" fn __system_property_get(name: [*:0]const u8, value: [*]u8) c_int;

/// The API level of the Android system the process runs on, 0 when it cannot be read.
fn androidApiLevel() u32 {
    var value: [92]u8 = undefined;
    const n = __system_property_get("ro.build.version.sdk", &value);
    return parseApiLevel(value[0..@intCast(@max(n, 0))]);
}

/// The API level in `ro.build.version.sdk`'s value, 0 when it is not a number (which the floor refuses).
pub fn parseApiLevel(text: []const u8) u32 {
    return std.fmt.parseInt(u32, text, 10) catch 0;
}

/// Whether `list` names the extension `wanted`.
pub fn hasExtension(list: []const vc.VkExtensionProperties, wanted: []const u8) bool {
    for (list) |*e| if (std.mem.eql(u8, std.mem.sliceTo(&e.extensionName, 0), wanted)) return true;
    return false;
}

// ---------------------------------------------------------------- what the core asks

/// Whether the port can run on `d`: no `refusal`, and at least WebGPU's default limits (see `adapter.shortfall`).
pub fn accepts(d: *const Description) bool {
    return refusal(d) == null and adapter_mod.shortfall(&limitsFor(d)) == null;
}

/// Whether `d` takes the Vulkan 1.1 path (`docs/design/android.md`, "Vulkan 1.1 path"): it is below 1.3.
pub fn takesFallback(d: *const Description) bool {
    return d.api_version < vk.required_version;
}

/// The PCI vendor ID of Imagination Technologies (PowerVR).
pub const imagination_vendor_id: u32 = 0x1010;

/// Why a device of vendor `vendor` on Android API level `api` is refused, or null: below Android 12 (API 31) for every GPU, below
/// Android 16 (API 36) for Imagination's. Chrome ships WebGPU on Android's Vulkan drivers from those versions only, the largest
/// body of testing against them there is (`docs/design/android.md`, "GPU path").
pub fn androidFloor(api: u32, vendor: u32) ?[]const u8 {
    if (api < 31) return "it runs on Android below 12 (API 31), whose Vulkan drivers WebGPU implementations refuse";
    if (vendor == imagination_vendor_id and api < 36) return "it is an Imagination GPU on Android below 16 (API 36), whose drivers WebGPU implementations refuse";
    return null;
}

/// Why the port cannot run on `d`, its limits aside, or null: Vulkan 1.1 or later, a graphics and compute queue family, the
/// Android floor (`androidFloor`), the features wgz's pipelines need, and below Vulkan 1.3 a build that carries the shaders the 1.1
/// path takes (`abi.spirv_1_1`).
pub fn refusal(d: *const Description) ?[]const u8 {
    return refusalWith(d, abi.spirv_1_1);
}

/// Why a device below Vulkan 1.3 is refused by a build without the SPIR-V the 1.1 path takes (`abi.spirv_1_1`).
pub const no_spirv_1_1 = "it is below Vulkan 1.3 and this build carries no shaders for Vulkan 1.1 (Android builds do)";

/// `refusal` with `spirv_1_1` as whether the build carries the 1.1 path's shaders.
pub fn refusalWith(d: *const Description, spirv_1_1: bool) ?[]const u8 {
    if (d.api_version < vk.min_version) return "it is Vulkan 1.0; the port needs 1.1";
    if (d.queue_family == null) return "it has no queue family with graphics and compute";
    if (d.android_api) |api| if (androidFloor(api, d.vendor_id)) |why| return why;
    const required = .{
        .{ "independent_blend", "independentBlend" },
        .{ "fragment_stores_and_atomics", "fragmentStoresAndAtomics" },
        .{ "full_draw_index_uint32", "fullDrawIndexUint32" },
        .{ "depth_bias_clamp", "depthBiasClamp" },
        .{ "robust_buffer_access", "robustBufferAccess" },
    };
    inline for (required) |f| if (!@field(d.features, f[0])) return "it lacks " ++ f[1];
    if (takesFallback(d)) return if (spirv_1_1) null else no_spirv_1_1;
    if (!d.features.uniform_buffer_standard_layout) return "it lacks uniformBufferStandardLayout";
    return null;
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
/// `texture_formats_tier2` (the format table's tiers, `format.tier1Supported`); from N5 `immediates`, where push constants hold 64
/// bytes (`maxPushConstantsSize`, which Vulkan guarantees at 128); from N6 `indirect_first_instance` (`drawIndirectFirstInstance`);
/// from N7 `multi_draw_indirect` (`multiDrawIndirect`) and with it `multi_draw_indirect_count` (Vulkan 1.2's `drawIndirectCount`);
/// from N8 `binding_arrays` (`shaderSampledImageArrayNonUniformIndexing` and `VK_EXT_robustness2`'s `nullDescriptor`); from N11
/// `depth_clip_control` (`depthClamp`), `clip_distances` (`shaderClipDistance`) and `dual_source_blending` (`dualSrcBlend`), all
/// Vulkan 1.0 features, so on the 1.1 path too; from N12 `shader_f16` (`shaderFloat16` and the two 16-bit buffer access features;
/// an f16 location goes through f32, so lavapipe, which lacks `storageInputOutput16`, has it), on the 1.1 path too; from N13 `subgroups` (every operation of WGSL's subgroup and
/// quad functions in compute and fragment shaders, from `VkPhysicalDeviceSubgroupProperties`, core in Vulkan 1.1 and with no feature
/// to enable, so on the 1.1 path too, but with `shaderSubgroupExtendedTypes` where `shader_f16` is); from N14b `shader_int64` (`shaderInt64`, a Vulkan 1.0 feature, so on the 1.1 path too) and
/// `shader_int64_atomics` (with it `shaderBufferInt64Atomics` and `shaderSharedInt64Atomics`, Vulkan 1.2's, or
/// `VK_KHR_shader_atomic_int64`'s on the 1.1 path).
/// The features the front end lacks are not reported; wgz's own features join as their slices land (native-features.md,
/// "Slices").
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
    if (d.limits.maxPushConstantsSize >= layout.max_immediate_size) set.insert(.immediates);
    if (d.features.draw_indirect_first_instance) set.insert(.indirect_first_instance);
    if (d.features.multi_draw_indirect) {
        set.insert(.multi_draw_indirect);
        if (d.features.draw_indirect_count) set.insert(.multi_draw_indirect_count);
    }
    if (d.features.sampled_image_array_non_uniform_indexing and d.features.null_descriptor) set.insert(.binding_arrays);
    if (d.features.depth_clamp) set.insert(.depth_clip_control);
    if (d.features.shader_clip_distance) set.insert(.clip_distances);
    if (d.features.dual_src_blend) set.insert(.dual_source_blending);
    const f = d.features;
    if (f.shader_float16 and f.storage_buffer_16bit_access and f.uniform_and_storage_buffer_16bit_access) set.insert(.shader_f16);
    // A device with both features runs subgroup operations on an f16 (WebGPU's `subgroups` and `shader-f16` are independent, and a
    // module with both may mix them), which Vulkan does only with `shaderSubgroupExtendedTypes`: where a device can do f16 and
    // lacks it, `subgroups` is not reported, rather than reported with a hole.
    if (d.subgroup.complete() and (!set.contains(.shader_f16) or f.shader_subgroup_extended_types)) set.insert(.subgroups);
    if (f.shader_int64) {
        set.insert(.shader_int64);
        if (f.shader_buffer_int64_atomics and f.shader_shared_int64_atomics) set.insert(.shader_int64_atomics);
    }
    return set;
}

/// The most draws one multi-draw makes on `d`: `maxDrawIndirectCount` (at least 65535 where `multiDrawIndirect` is), at most the
/// port's bound (`adapter.max_multi_draw_count`).
pub fn multiDrawCountOf(d: *const Description) u32 {
    return @min(d.limits.maxDrawIndirectCount, adapter_mod.max_multi_draw_count);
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
            .meets_requirements = refusal(&self.desc) == null,
            .refusal = refusal(&self.desc),
            .unmet_limit = adapter_mod.shortfall(&limitsFor(&self.desc)),
        };
    }

    /// What `wgpuAdapterGetInfo` reports: the device name, the driver name and info.
    pub fn identity(self: *const Adapter) adapter_mod.Identity {
        const has_subgroups = self.features().contains(.subgroups);
        return .{
            .name = self.desc.name(),
            .driver = std.mem.sliceTo(&self.desc.driver_name, 0),
            .driver_info = std.mem.sliceTo(&self.desc.driver_info, 0),
            .backend = c.WGPUBackendType_Vulkan,
            .device_type = deviceType(self.desc.device_type),
            .vendor_id = self.desc.vendor_id,
            .device_id = self.desc.device_id,
            .cache_key = &self.desc.cache_key,
            .subgroup_min_size = if (has_subgroups) self.desc.subgroup.smallest() else 0,
            .subgroup_max_size = if (has_subgroups) self.desc.subgroup.largest() else 0,
        };
    }

    /// The features it reports (`featuresFor`).
    pub fn features(self: *const Adapter) FeatureSet {
        var set = featuresFor(&self.desc);
        // A device on the 1.1 path enables no Vulkan 1.2 feature: one forced there (wgz's own tests) has no `drawIndirectCount`
        // and no non-uniform indexing.
        if (@import("device.zig").takesFallback(self)) {
            set.remove(.multi_draw_indirect_count);
            set.remove(.binding_arrays);
        }
        return set;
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

    /// The most draws one multi-draw may make (`multiDrawCountOf` its description).
    pub fn maxMultiDrawCount(self: *const Adapter) u32 {
        return multiDrawCountOf(&self.desc);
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
    d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.queue_family = null;
    try testing.expect(!accepts(&d));
    try testing.expectEqualStrings("it has no queue family with graphics and compute", refusal(&d).?);
    inline for (.{
        .{ "independent_blend", "independentBlend" },
        .{ "fragment_stores_and_atomics", "fragmentStoresAndAtomics" },
        .{ "full_draw_index_uint32", "fullDrawIndexUint32" },
        .{ "depth_bias_clamp", "depthBiasClamp" },
        .{ "robust_buffer_access", "robustBufferAccess" },
        .{ "uniform_buffer_standard_layout", "uniformBufferStandardLayout" },
    }) |f| {
        d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
        @field(d.features, f[0]) = false;
        try testing.expect(!accepts(&d));
        try testing.expectEqualStrings("it lacks " ++ f[1], refusal(&d).?);
    }
    d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.features.sampler_anisotropy = false; // optional
    d.features.shader_storage_image_extended_formats = false;
    d.features.shader_storage_image_write_without_format = false;
    d.features.sample_rate_shading = false;
    try testing.expect(accepts(&d));
}

/// A Vulkan 1.1 device with the Vulkan 1.0 features the port requires and nothing of 1.2 (no `uniformBufferStandardLayout`).
fn vulkan11Desc() Description {
    var d = testDesc("v11", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU);
    d.api_version = vk.makeVersion(1, 1, 128);
    d.features.uniform_buffer_standard_layout = false;
    return d;
}

test "a Vulkan 1.1 device with the 1.0 features is one the 1.1 path runs on, and a 1.0 device is refused" {
    var d = vulkan11Desc();
    try testing.expect(refusalWith(&d, true) == null);
    d.api_version = vk.makeVersion(1, 2, 0); // a 1.2 device takes the 1.1 path too
    try testing.expect(refusalWith(&d, true) == null);
    try testing.expect(takesFallback(&d));
    d.api_version = vk.makeVersion(1, 3, 0);
    try testing.expect(!takesFallback(&d));
    d.api_version = vk.makeVersion(1, 0, 61);
    try testing.expectEqualStrings("it is Vulkan 1.0; the port needs 1.1", refusalWith(&d, true).?);
    d = vulkan11Desc();
    d.features.full_draw_index_uint32 = false;
    try testing.expectEqualStrings("it lacks fullDrawIndexUint32", refusalWith(&d, true).?);
}

test "a build without the 1.1 path's shaders refuses a device below 1.3, and takes a 1.3 device all the same" {
    var d = vulkan11Desc();
    try testing.expectEqualStrings(no_spirv_1_1, refusalWith(&d, false).?);
    d.api_version = vk.makeVersion(1, 3, 0);
    d.features.uniform_buffer_standard_layout = true;
    try testing.expect(refusalWith(&d, false) == null);
    // A test build carries them: it forces the path on any device.
    try testing.expect(abi.spirv_1_1);
}

test "a Vulkan 1.1 device with the 1.0 features is accepted by a build that carries the 1.1 path's shaders" {
    const d = vulkan11Desc();
    try testing.expect(refusal(&d) == null);
    try testing.expect(accepts(&d));
}

test "on Android a device is refused below API 31, and an Imagination GPU below API 36" {
    try testing.expectEqualStrings("it runs on Android below 12 (API 31), whose Vulkan drivers WebGPU implementations refuse", androidFloor(30, 0x5143).?);
    try testing.expect(androidFloor(31, 0x5143) == null); // Qualcomm
    try testing.expect(androidFloor(31, 0x13B5) == null); // Arm
    try testing.expectEqualStrings("it is an Imagination GPU on Android below 16 (API 36), whose drivers WebGPU implementations refuse", androidFloor(35, imagination_vendor_id).?);
    try testing.expect(androidFloor(36, imagination_vendor_id) == null);
    try testing.expectEqualStrings("it runs on Android below 12 (API 31), whose Vulkan drivers WebGPU implementations refuse", androidFloor(30, imagination_vendor_id).?);

    // The floor is part of what a description is judged by, ahead of the features; off Android there is no API level to judge.
    var d = vulkan11Desc();
    d.android_api = 30;
    d.features.independent_blend = false;
    try testing.expectEqualStrings(androidFloor(30, 0).?, refusalWith(&d, true).?);
    d = testDesc("phone", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU);
    d.vendor_id = imagination_vendor_id;
    d.android_api = 35;
    try testing.expect(!accepts(&d));
    d.android_api = 36;
    try testing.expect(accepts(&d));
    d.android_api = null;
    try testing.expect(accepts(&d));
}

test "the Android API level is read from the system property's digits" {
    try testing.expectEqual(@as(u32, 35), parseApiLevel("35"));
    try testing.expectEqual(@as(u32, 0), parseApiLevel(""));
    try testing.expectEqual(@as(u32, 0), parseApiLevel("Baklava"));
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
    try testing.expect(cand.meets_requirements and cand.unmet_limit == null and cand.accepted() and cand.refusal == null);
    a.desc.limits.maxImageDimension2D = 4096;
    try testing.expectEqualStrings("maxTextureDimension2D", a.candidate().unmet_limit.?);
    a.desc.features.depth_bias_clamp = false;
    try testing.expect(!a.candidate().meets_requirements);
    try testing.expectEqualStrings("it lacks depthBiasClamp", a.candidate().refusal.?);
    a.desc.features.depth_bias_clamp = true;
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

test "shader-f16 is reported where shaderFloat16 and the two 16-bit buffer access features are, whatever storageInputOutput16 says" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(featuresFor(&d).contains(.shader_f16));
    // Each one short.
    inline for (.{ "shader_float16", "storage_buffer_16bit_access", "uniform_and_storage_buffer_16bit_access" }) |name| {
        var short = d;
        @field(short.features, name) = false;
        try testing.expect(!featuresFor(&short).contains(.shader_f16));
    }
    // An f16 at a location is an f32 one on the wire: lavapipe has no storageInputOutput16, and has the feature.
    d.features.storage_input_output_16 = false;
    try testing.expect(featuresFor(&d).contains(.shader_f16));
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
        .maxPushConstantsSize = 256,
        .maxDrawIndirectCount = std.math.maxInt(u32),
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
    try testing.expect(refusal(&d) == null);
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

test "shader-int64 is reported where shaderInt64 is, shader-int64-atomics where the buffer and shared 64-bit atomics are too" {
    var d = testDesc("a", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    try testing.expect(featuresFor(&d).contains(.shader_int64) and featuresFor(&d).contains(.shader_int64_atomics));
    var none = d;
    none.features.shader_int64 = false;
    // The atomics are no use without the type.
    try testing.expect(!featuresFor(&none).contains(.shader_int64) and !featuresFor(&none).contains(.shader_int64_atomics));
    inline for (.{ "shader_buffer_int64_atomics", "shader_shared_int64_atomics" }) |name| {
        var short = d;
        @field(short.features, name) = false;
        try testing.expect(featuresFor(&short).contains(.shader_int64) and !featuresFor(&short).contains(.shader_int64_atomics));
    }
}

test "asking for shader-int64-atomics asks for shader-int64 too" {
    var set: FeatureSet = .empty;
    set.insert(.shader_int64_atomics);
    adapter_mod.withImplied(&set);
    try testing.expect(set.contains(.shader_int64));
}
