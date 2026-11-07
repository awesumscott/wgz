//! A software Vulkan for the port's unit tests: the entry points a1 calls, answering from a `Config`. The whole instance, adapter
//! and device stack runs against it with no driver, so refcount teardown, selection over several devices, rejection paths and
//! device loss are tested without a GPU. Global state, reset by every test; tests run one at a time.
const std = @import("std");
const vk = @import("vk.zig");
const adapter = @import("adapter.zig");

const vc = vk.c;

/// One fake physical device.
pub const Device = struct {
    desc: adapter.Description,
    /// Whether it has a queue family with graphics and compute.
    graphics: bool = true,
};

/// What the fake driver answers.
pub const Config = struct {
    instance_version: u32 = vk.makeVersion(1, 4, 305),
    devices: []const Device = &.{},
    create_instance: vc.VkResult = vc.VK_SUCCESS,
    create_device: vc.VkResult = vc.VK_SUCCESS,
    /// Whether the loader offers `VK_LAYER_KHRONOS_validation`.
    validation_layer: bool = false,
    /// Entry points the loader does not know.
    hidden: []const []const u8 = &.{},
    wait_result: vc.VkResult = vc.VK_SUCCESS,
    counter_result: vc.VkResult = vc.VK_SUCCESS,
    /// Called from inside `vkWaitSemaphores` and `vkGetSemaphoreCounterValue`, to check what the port holds while it is there.
    on_wait: ?*const fn () void = null,
    on_counter: ?*const fn () void = null,
    /// What `vkGetSemaphoreCounterValue` reports.
    counter_value: u64 = 0,
};

/// What the fake driver saw.
pub const Seen = struct {
    live_instances: i32 = 0,
    live_devices: i32 = 0,
    live_semaphores: i32 = 0,
    live_messengers: i32 = 0,
    enabled_layer_count: u32 = 0,
    enabled_instance_extensions: [8][64]u8 = undefined,
    enabled_instance_extension_count: usize = 0,
    device_extension_count: u32 = 0,
    device_queue_family: u32 = 0,
    timeline_semaphore_enabled: bool = false,
    dynamic_rendering_enabled: bool = false,
    synchronization2_enabled: bool = false,
    maintenance4_enabled: bool = false,
    timeline_semaphore_created: bool = false,
    wait_calls: u32 = 0,
    wait_timeout_ns: u64 = 0,
    wait_value: u64 = 0,
    idle_waits: u32 = 0,

    /// Whether the instance was created with the extension `name`.
    pub fn hasInstanceExtension(self: *const Seen, name: []const u8) bool {
        for (self.enabled_instance_extensions[0..self.enabled_instance_extension_count]) |*e| {
            if (std.mem.eql(u8, std.mem.sliceTo(e, 0), name)) return true;
        }
        return false;
    }
};

pub var config: Config = .{};
pub var seen: Seen = .{};

/// Starts a test with `c` and clears what was seen.
pub fn reset(c: Config) void {
    config = c;
    seen = .{};
}

/// The fake loader.
pub fn getter() vk.InstanceGetter {
    return .{ .gipa = impl.vkGetInstanceProcAddr };
}

fn lookup(name: []const u8) vc.PFN_vkVoidFunction {
    for (config.hidden) |h| if (std.mem.eql(u8, h, name)) return null;
    inline for (@typeInfo(impl).@"struct".decl_names) |d| {
        if (std.mem.eql(u8, name, d)) return @ptrCast(&@field(impl, d));
    }
    return null;
}

test "the fake loader returns null for a name it does not implement or hides" {
    reset(.{});
    try std.testing.expect(lookup("vkNoSuchFunction") == null);
    try std.testing.expect(lookup("vkCreateInstance") != null);
    reset(.{ .hidden = &.{"vkCreateInstance"} });
    defer reset(.{});
    try std.testing.expect(lookup("vkCreateInstance") == null);
}

fn handle(comptime T: type, tag: usize) T {
    return @ptrFromInt(tag);
}

fn twoCall(comptime T: type, items: []const T, count: [*c]u32, out: [*c]T) vc.VkResult {
    if (out == null) {
        count.* = @intCast(items.len);
        return vc.VK_SUCCESS;
    }
    const n = @min(count.*, items.len);
    for (items[0..n], 0..) |it, i| out[i] = it;
    count.* = @intCast(n);
    return if (n < items.len) vc.VK_INCOMPLETE else vc.VK_SUCCESS;
}

fn extension(name: []const u8) vc.VkExtensionProperties {
    var e: vc.VkExtensionProperties = .{};
    @memcpy(e.extensionName[0..name.len], name);
    return e;
}

fn deviceIndex(physical: vc.VkPhysicalDevice) usize {
    return @intFromPtr(physical) - 0x2000;
}

const impl = struct {
    pub fn vkGetInstanceProcAddr(_: vc.VkInstance, name: [*c]const u8) callconv(.c) vc.PFN_vkVoidFunction {
        return lookup(std.mem.span(name));
    }

    pub fn vkGetDeviceProcAddr(_: vc.VkDevice, name: [*c]const u8) callconv(.c) vc.PFN_vkVoidFunction {
        return lookup(std.mem.span(name));
    }

    pub fn vkEnumerateInstanceVersion(out: [*c]u32) callconv(.c) vc.VkResult {
        out.* = config.instance_version;
        return vc.VK_SUCCESS;
    }

    pub fn vkEnumerateInstanceExtensionProperties(_: [*c]const u8, count: [*c]u32, out: [*c]vc.VkExtensionProperties) callconv(.c) vc.VkResult {
        const list = [_]vc.VkExtensionProperties{ extension("VK_KHR_surface"), extension("VK_EXT_debug_utils") };
        return twoCall(vc.VkExtensionProperties, &list, count, out);
    }

    pub fn vkEnumerateInstanceLayerProperties(count: [*c]u32, out: [*c]vc.VkLayerProperties) callconv(.c) vc.VkResult {
        var layer: vc.VkLayerProperties = .{};
        const name = "VK_LAYER_KHRONOS_validation";
        @memcpy(layer.layerName[0..name.len], name);
        return twoCall(vc.VkLayerProperties, if (config.validation_layer) &.{layer} else &.{}, count, out);
    }

    pub fn vkCreateDebugUtilsMessengerEXT(_: vc.VkInstance, _: [*c]const vc.VkDebugUtilsMessengerCreateInfoEXT, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDebugUtilsMessengerEXT) callconv(.c) vc.VkResult {
        out.* = handle(vc.VkDebugUtilsMessengerEXT, 0x6000);
        seen.live_messengers += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDebugUtilsMessengerEXT(_: vc.VkInstance, _: vc.VkDebugUtilsMessengerEXT, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_messengers -= 1;
    }

    pub fn vkCreateInstance(info: [*c]const vc.VkInstanceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkInstance) callconv(.c) vc.VkResult {
        if (config.create_instance != vc.VK_SUCCESS) return config.create_instance;
        seen.enabled_instance_extension_count = info.*.enabledExtensionCount;
        seen.enabled_layer_count = info.*.enabledLayerCount;
        for (0..info.*.enabledExtensionCount) |i| {
            const name = std.mem.span(info.*.ppEnabledExtensionNames[i]);
            seen.enabled_instance_extensions[i] = @splat(0);
            @memcpy(seen.enabled_instance_extensions[i][0..name.len], name);
        }
        out.* = handle(vc.VkInstance, 0x1000);
        seen.live_instances += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyInstance(_: vc.VkInstance, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_instances -= 1;
    }

    pub fn vkEnumeratePhysicalDevices(_: vc.VkInstance, count: [*c]u32, out: [*c]vc.VkPhysicalDevice) callconv(.c) vc.VkResult {
        var all: [8]vc.VkPhysicalDevice = undefined;
        for (config.devices, 0..) |_, i| all[i] = handle(vc.VkPhysicalDevice, 0x2000 + i);
        return twoCall(vc.VkPhysicalDevice, all[0..config.devices.len], count, out);
    }

    pub fn vkGetPhysicalDeviceProperties2(physical: vc.VkPhysicalDevice, props: [*c]vc.VkPhysicalDeviceProperties2) callconv(.c) void {
        const d = &config.devices[deviceIndex(physical)].desc;
        props.*.properties.apiVersion = d.api_version;
        props.*.properties.deviceType = d.device_type;
        props.*.properties.vendorID = d.vendor_id;
        props.*.properties.deviceID = d.device_id;
        props.*.properties.deviceName = d.device_name;
        props.*.properties.limits = d.limits;
        var node: [*c]vc.VkBaseOutStructure = @ptrCast(@alignCast(props.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            switch (node.*.sType) {
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES => {
                    const drv: [*c]vc.VkPhysicalDeviceDriverProperties = @ptrCast(@alignCast(node));
                    drv.*.driverName = d.driver_name;
                    drv.*.driverInfo = d.driver_info;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_MAINTENANCE_4_PROPERTIES => {
                    const m4: [*c]vc.VkPhysicalDeviceMaintenance4Properties = @ptrCast(@alignCast(node));
                    m4.*.maxBufferSize = d.max_buffer_size;
                },
                else => {},
            }
        }
    }

    pub fn vkGetPhysicalDeviceFeatures2(physical: vc.VkPhysicalDevice, feats: [*c]vc.VkPhysicalDeviceFeatures2) callconv(.c) void {
        const f = config.devices[deviceIndex(physical)].desc.features;
        feats.*.features.independentBlend = @intFromBool(f.independent_blend);
        feats.*.features.fragmentStoresAndAtomics = @intFromBool(f.fragment_stores_and_atomics);
        feats.*.features.fullDrawIndexUint32 = @intFromBool(f.full_draw_index_uint32);
        feats.*.features.depthBiasClamp = @intFromBool(f.depth_bias_clamp);
        feats.*.features.samplerAnisotropy = @intFromBool(f.sampler_anisotropy);
    }

    pub fn vkGetPhysicalDeviceQueueFamilyProperties(physical: vc.VkPhysicalDevice, count: [*c]u32, out: [*c]vc.VkQueueFamilyProperties) callconv(.c) void {
        const dev = config.devices[deviceIndex(physical)];
        // Families before the graphics one carry transfer only; a device without graphics has just that.
        const graphics_at = if (dev.graphics) dev.desc.queue_family orelse 0 else 0;
        var families: [8]vc.VkQueueFamilyProperties = undefined;
        const n: usize = if (dev.graphics) graphics_at + 1 else 1;
        for (families[0..n], 0..) |*f, i| {
            f.* = .{ .queueFlags = if (dev.graphics and i == graphics_at) vc.VK_QUEUE_GRAPHICS_BIT | vc.VK_QUEUE_COMPUTE_BIT | vc.VK_QUEUE_TRANSFER_BIT else vc.VK_QUEUE_TRANSFER_BIT, .queueCount = 1 };
        }
        _ = twoCall(vc.VkQueueFamilyProperties, families[0..n], count, out);
    }

    pub fn vkEnumerateDeviceExtensionProperties(physical: vc.VkPhysicalDevice, _: [*c]const u8, count: [*c]u32, out: [*c]vc.VkExtensionProperties) callconv(.c) vc.VkResult {
        const list = [_]vc.VkExtensionProperties{ extension("VK_KHR_maintenance1"), extension("VK_KHR_swapchain") };
        const n: usize = if (config.devices[deviceIndex(physical)].desc.has_swapchain) 2 else 1;
        return twoCall(vc.VkExtensionProperties, list[0..n], count, out);
    }

    pub fn vkCreateDevice(_: vc.VkPhysicalDevice, info: [*c]const vc.VkDeviceCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDevice) callconv(.c) vc.VkResult {
        if (config.create_device != vc.VK_SUCCESS) return config.create_device;
        seen.device_extension_count = info.*.enabledExtensionCount;
        seen.device_queue_family = info.*.pQueueCreateInfos[0].queueFamilyIndex;
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(info.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            switch (node.*.sType) {
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_2_FEATURES => {
                    const f: [*c]const vc.VkPhysicalDeviceVulkan12Features = @ptrCast(@alignCast(node));
                    seen.timeline_semaphore_enabled = f.*.timelineSemaphore != 0;
                },
                vc.VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES => {
                    const f: [*c]const vc.VkPhysicalDeviceVulkan13Features = @ptrCast(@alignCast(node));
                    seen.dynamic_rendering_enabled = f.*.dynamicRendering != 0;
                    seen.synchronization2_enabled = f.*.synchronization2 != 0;
                    seen.maintenance4_enabled = f.*.maintenance4 != 0;
                },
                else => {},
            }
        }
        out.* = handle(vc.VkDevice, 0x3000);
        seen.live_devices += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyDevice(_: vc.VkDevice, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_devices -= 1;
    }

    pub fn vkGetDeviceQueue(_: vc.VkDevice, _: u32, _: u32, out: [*c]vc.VkQueue) callconv(.c) void {
        out.* = handle(vc.VkQueue, 0x4000);
    }

    pub fn vkCreateSemaphore(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkSemaphore) callconv(.c) vc.VkResult {
        const type_info: [*c]const vc.VkSemaphoreTypeCreateInfo = @ptrCast(@alignCast(info.*.pNext));
        seen.timeline_semaphore_created = type_info != null and type_info.*.sType == vc.VK_STRUCTURE_TYPE_SEMAPHORE_TYPE_CREATE_INFO and
            type_info.*.semaphoreType == vc.VK_SEMAPHORE_TYPE_TIMELINE and type_info.*.initialValue == 0;
        out.* = handle(vc.VkSemaphore, 0x5000);
        seen.live_semaphores += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroySemaphore(_: vc.VkDevice, _: vc.VkSemaphore, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_semaphores -= 1;
    }

    pub fn vkGetSemaphoreCounterValue(_: vc.VkDevice, _: vc.VkSemaphore, out: [*c]u64) callconv(.c) vc.VkResult {
        if (config.on_counter) |f| f();
        out.* = config.counter_value;
        return config.counter_result;
    }

    pub fn vkWaitSemaphores(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreWaitInfo, timeout: u64) callconv(.c) vc.VkResult {
        if (config.on_wait) |f| f();
        seen.wait_calls += 1;
        seen.wait_timeout_ns = timeout;
        seen.wait_value = info.*.pValues[0];
        return config.wait_result;
    }

    pub fn vkDeviceWaitIdle(_: vc.VkDevice) callconv(.c) vc.VkResult {
        seen.idle_waits += 1;
        return vc.VK_SUCCESS;
    }
};
