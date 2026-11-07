//! A software Vulkan for the port's unit tests: the entry points the port calls, answering from a `Config`. The whole instance,
//! adapter, device, memory, buffer and queue stack runs against it with no driver, so refcount teardown, selection over several
//! devices, rejection paths, device loss, copies and mapping are tested without a GPU. Memory is real (heap bytes, poisoned when a
//! buffer is bound to it so a missing zero-init shows), a submission's recorded copies and fills execute when the timeline counter reaches its serial
//! (at once unless `auto_complete` is off, which leaves the counter to the test), and destroying, freeing or resetting what an
//! unfinished submission uses is counted as a violation. Global state, reset by every test; tests run one at a time.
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
    /// Whether `vkQueueSubmit2` raises the timeline to the serial it signals at once (the GPU is infinitely fast). Off, the test
    /// moves `counter_value` itself.
    auto_complete: bool = true,
    /// `VkMemoryRequirements.memoryTypeBits` and `alignment` of every buffer, and whether the driver prefers dedicated memory.
    type_bits: u32 = 0xFFFF_FFFF,
    buffer_alignment: u64 = 16,
    prefer_dedicated: bool = false,
    /// Fail the call after this many (of the memory, buffer, command and submit calls that return a result), with `fail_result`.
    fail_at: ?u32 = null,
    fail_result: vc.VkResult = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY,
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
    live_memories: i32 = 0,
    live_buffers: i32 = 0,
    live_pools: i32 = 0,
    memory_allocs: u32 = 0,
    dedicated_allocs: u32 = 0,
    last_memory_size: u64 = 0,
    last_memory_type: u32 = 0,
    mapped_memories: i32 = 0,
    buffer_creates: u32 = 0,
    last_buffer_size: u64 = 0,
    last_buffer_usage: u32 = 0,
    cmd_allocs: u32 = 0,
    submits: u32 = 0,
    /// The command buffers of the last submit and the serial it signalled; `submit_cmds` is how many each submit carried.
    last_submit_cmds: u32 = 0,
    last_signal: u64 = 0,
    submit_cmds: [32]u32 = @splat(0),
    barrier_calls: u32 = 0,
    memory_barriers: u32 = 0,
    host_barriers: u32 = 0,
    last_barrier_src_stage: u64 = 0,
    last_barrier_dst_stage: u64 = 0,
    copies: u32 = 0,
    fills: u32 = 0,
    flushes: u32 = 0,
    invalidates: u32 = 0,
    last_flush_offset: u64 = 0,
    last_flush_size: u64 = 0,
    last_bind_offset: u64 = 0,
    /// Things the port did that Vulkan forbids (copies out of range, missing usage, an unended command buffer submitted).
    violations: u32 = 0,
    /// Calls that count for `Config.fail_at`, and whether one was failed.
    counted_calls: u32 = 0,
    failed_a_call: bool = false,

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
    queued_len = 0;
    executed_through = 0;
    dead = false;
    for (&cmds) |*cmd| {
        cmd.ops.deinit(std.heap.page_allocator);
        cmd.* = .{};
    }
    for (&mems) |*m| {
        if (m.used) std.heap.page_allocator.free(m.data);
        m.* = .{};
    }
    bufs = @splat(.{});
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
        if (config.counter_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
        syncExecute();
        out.* = config.counter_value;
        return config.counter_result;
    }

    pub fn vkWaitSemaphores(_: vc.VkDevice, info: [*c]const vc.VkSemaphoreWaitInfo, timeout: u64) callconv(.c) vc.VkResult {
        if (config.on_wait) |f| f();
        seen.wait_calls += 1;
        seen.wait_timeout_ns = timeout;
        seen.wait_value = info.*.pValues[0];
        // A wait that succeeds means the GPU got there.
        if (config.wait_result == vc.VK_SUCCESS) config.counter_value = @max(config.counter_value, info.*.pValues[0]);
        if (config.wait_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
        syncExecute();
        return config.wait_result;
    }

    pub fn vkDeviceWaitIdle(_: vc.VkDevice) callconv(.c) vc.VkResult {
        seen.idle_waits += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkGetPhysicalDeviceMemoryProperties(physical: vc.VkPhysicalDevice, out: [*c]vc.VkPhysicalDeviceMemoryProperties) callconv(.c) void {
        out.* = config.devices[deviceIndex(physical)].desc.memory;
    }

    pub fn vkAllocateMemory(_: vc.VkDevice, info: [*c]const vc.VkMemoryAllocateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkDeviceMemory) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&mems, 0..) |*m, i| {
            if (!m.used) break i;
        } else return vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
        const size: usize = @intCast(info.*.allocationSize);
        mems[i] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, size) catch return vc.VK_ERROR_OUT_OF_HOST_MEMORY };
        var node: [*c]const vc.VkBaseInStructure = @ptrCast(@alignCast(info.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_ALLOCATE_INFO) seen.dedicated_allocs += 1;
        }
        out.* = handle(vc.VkDeviceMemory, memory_tag + i * 8);
        seen.live_memories += 1;
        seen.memory_allocs += 1;
        seen.last_memory_size = size;
        seen.last_memory_type = info.*.memoryTypeIndex;
        return vc.VK_SUCCESS;
    }

    pub fn vkFreeMemory(_: vc.VkDevice, memory: vc.VkDeviceMemory, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const m = &mems[memoryIndex(memory)];
        std.debug.assert(m.used);
        for (bufs) |b| {
            if (b.used and b.bound and b.mem == memoryIndex(memory) and busy(b)) seen.violations += 1;
        }
        if (m.mapped) seen.mapped_memories -= 1;
        std.heap.page_allocator.free(m.data);
        m.* = .{};
        seen.live_memories -= 1;
    }

    pub fn vkMapMemory(_: vc.VkDevice, memory: vc.VkDeviceMemory, _: vc.VkDeviceSize, _: vc.VkDeviceSize, _: vc.VkMemoryMapFlags, out: [*c]?*anyopaque) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const m = &mems[memoryIndex(memory)];
        m.mapped = true;
        seen.mapped_memories += 1;
        out.* = m.data.ptr;
        return vc.VK_SUCCESS;
    }

    pub fn vkFlushMappedMemoryRanges(_: vc.VkDevice, count: u32, ranges: [*c]const vc.VkMappedMemoryRange) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (ranges[0..count]) |r| checkRange(r);
        seen.flushes += 1;
        seen.last_flush_offset = ranges[0].offset;
        seen.last_flush_size = ranges[0].size;
        return vc.VK_SUCCESS;
    }

    pub fn vkInvalidateMappedMemoryRanges(_: vc.VkDevice, count: u32, ranges: [*c]const vc.VkMappedMemoryRange) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (ranges[0..count]) |r| checkRange(r);
        seen.invalidates += 1;
        seen.last_flush_offset = ranges[0].offset;
        seen.last_flush_size = ranges[0].size;
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateBuffer(_: vc.VkDevice, info: [*c]const vc.VkBufferCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const i = for (&bufs, 0..) |*b, i| {
            if (!b.used) break i;
        } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
        if (info.*.size == 0) seen.violations += 1;
        bufs[i] = .{ .used = true, .size = info.*.size, .usage = info.*.usage };
        out.* = handle(vc.VkBuffer, buffer_tag + i * 8);
        seen.live_buffers += 1;
        seen.buffer_creates += 1;
        seen.last_buffer_size = info.*.size;
        seen.last_buffer_usage = info.*.usage;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyBuffer(_: vc.VkDevice, buffer: vc.VkBuffer, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        const b = &bufs[bufferIndex(buffer)];
        std.debug.assert(b.used);
        if (busy(b.*)) seen.violations += 1;
        b.* = .{};
        seen.live_buffers -= 1;
    }

    pub fn vkGetBufferMemoryRequirements2(_: vc.VkDevice, info: [*c]const vc.VkBufferMemoryRequirementsInfo2, out: [*c]vc.VkMemoryRequirements2) callconv(.c) void {
        const b = bufs[bufferIndex(info.*.buffer)];
        out.*.memoryRequirements = .{
            .size = std.mem.alignForward(u64, b.size, config.buffer_alignment),
            .alignment = config.buffer_alignment,
            .memoryTypeBits = config.type_bits,
        };
        var node: [*c]vc.VkBaseOutStructure = @ptrCast(@alignCast(out.*.pNext));
        while (node != null) : (node = node.*.pNext) {
            if (node.*.sType == vc.VK_STRUCTURE_TYPE_MEMORY_DEDICATED_REQUIREMENTS) {
                const d: [*c]vc.VkMemoryDedicatedRequirements = @ptrCast(@alignCast(node));
                d.*.prefersDedicatedAllocation = @intFromBool(config.prefer_dedicated);
            }
        }
    }

    pub fn vkBindBufferMemory2(_: vc.VkDevice, count: u32, infos: [*c]const vc.VkBindBufferMemoryInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (infos[0..count]) |info| {
            const b = &bufs[bufferIndex(info.buffer)];
            const m = &mems[memoryIndex(info.memory)];
            if (info.memoryOffset + b.size > m.data.len or b.bound) {
                seen.violations += 1;
                continue;
            }
            b.bound = true;
            b.mem = memoryIndex(info.memory);
            b.offset = info.memoryOffset;
            seen.last_bind_offset = info.memoryOffset;
            @memset(m.data[@intCast(b.offset)..][0..@intCast(b.size)], 0xAA);
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkCreateCommandPool(_: vc.VkDevice, _: [*c]const vc.VkCommandPoolCreateInfo, _: [*c]const vc.VkAllocationCallbacks, out: [*c]vc.VkCommandPool) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        out.* = handle(vc.VkCommandPool, 0x8000);
        seen.live_pools += 1;
        return vc.VK_SUCCESS;
    }

    pub fn vkDestroyCommandPool(_: vc.VkDevice, _: vc.VkCommandPool, _: [*c]const vc.VkAllocationCallbacks) callconv(.c) void {
        seen.live_pools -= 1;
        for (&cmds) |*cmd| {
            cmd.ops.deinit(std.heap.page_allocator);
            cmd.* = .{};
        }
    }

    pub fn vkAllocateCommandBuffers(_: vc.VkDevice, info: [*c]const vc.VkCommandBufferAllocateInfo, out: [*c]vc.VkCommandBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (0..info.*.commandBufferCount) |n| {
            const i = for (&cmds, 0..) |*cmd, i| {
                if (!cmd.used) break i;
            } else return vc.VK_ERROR_OUT_OF_HOST_MEMORY;
            cmds[i] = .{ .used = true };
            out[n] = handle(vc.VkCommandBuffer, cmd_tag + i * 8);
            seen.cmd_allocs += 1;
        }
        return vc.VK_SUCCESS;
    }

    pub fn vkResetCommandBuffer(cmd: vc.VkCommandBuffer, _: vc.VkCommandBufferResetFlags) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.inflight and !dead) seen.violations += 1;
        slot.ops.clearRetainingCapacity();
        slot.state = .initial;
        return vc.VK_SUCCESS;
    }

    pub fn vkBeginCommandBuffer(cmd: vc.VkCommandBuffer, _: [*c]const vc.VkCommandBufferBeginInfo) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .initial) seen.violations += 1;
        slot.state = .recording;
        return vc.VK_SUCCESS;
    }

    pub fn vkEndCommandBuffer(cmd: vc.VkCommandBuffer) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) seen.violations += 1;
        slot.state = .executable;
        return vc.VK_SUCCESS;
    }

    pub fn vkCmdCopyBuffer(cmd: vc.VkCommandBuffer, src: vc.VkBuffer, dst: vc.VkBuffer, count: u32, regions: [*c]const vc.VkBufferCopy) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) seen.violations += 1;
        for (regions[0..count]) |r| slot.ops.append(std.heap.page_allocator, .{ .copy = .{ .src = bufferIndex(src), .dst = bufferIndex(dst), .src_offset = r.srcOffset, .dst_offset = r.dstOffset, .size = r.size } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdFillBuffer(cmd: vc.VkCommandBuffer, dst: vc.VkBuffer, offset: vc.VkDeviceSize, size: vc.VkDeviceSize, value: u32) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) seen.violations += 1;
        slot.ops.append(std.heap.page_allocator, .{ .fill = .{ .dst = bufferIndex(dst), .offset = offset, .size = size, .value = value } }) catch @panic("fake: out of memory");
    }

    pub fn vkCmdPipelineBarrier2(cmd: vc.VkCommandBuffer, info: [*c]const vc.VkDependencyInfo) callconv(.c) void {
        const slot = &cmds[cmdIndex(cmd)];
        if (slot.state != .recording) seen.violations += 1;
        slot.ops.append(std.heap.page_allocator, .{ .barrier = .{ .count = info.*.memoryBarrierCount, .first = info.*.pMemoryBarriers[0] } }) catch @panic("fake: out of memory");
    }

    pub fn vkQueueSubmit2(_: vc.VkQueue, count: u32, submits: [*c]const vc.VkSubmitInfo2, _: vc.VkFence) callconv(.c) vc.VkResult {
        if (failNow()) return config.fail_result;
        for (submits[0..count]) |sub| {
            if (seen.submits < seen.submit_cmds.len) seen.submit_cmds[seen.submits] = sub.commandBufferInfoCount;
            seen.submits += 1;
            seen.last_submit_cmds = sub.commandBufferInfoCount;
            const signal = sub.pSignalSemaphoreInfos[0].value;
            seen.last_signal = signal;
            var entry: Queued = .{ .serial = signal };
            for (sub.pCommandBufferInfos[0..sub.commandBufferInfoCount]) |ci| {
                const idx = cmdIndex(ci.commandBuffer);
                entry.cmds[entry.n] = idx;
                entry.n += 1;
                cmds[idx].inflight = true;
                for (cmds[idx].ops.items) |op| switch (op) {
                    .copy => |cp| {
                        bufs[cp.src].inflight = signal;
                        bufs[cp.dst].inflight = signal;
                    },
                    .fill => |f| bufs[f.dst].inflight = signal,
                    .barrier => {},
                };
            }
            queued[queued_len] = entry;
            queued_len += 1;
            if (config.auto_complete) config.counter_value = @max(config.counter_value, signal);
        }
        syncExecute();
        return vc.VK_SUCCESS;
    }
};

// ---------------------------------------------------------------- memory, buffers and commands

const memory_tag = 0x10_0000;
const buffer_tag = 0x20_0000;
const cmd_tag = 0x30_0000;

const Mem = struct {
    used: bool = false,
    mapped: bool = false,
    data: []u8 = &.{},
};

const Queued = struct { serial: u64, cmds: [2]usize = .{ 0, 0 }, n: u8 = 0 };

var queued: [64]Queued = undefined;
var queued_len: usize = 0;
/// The highest serial whose work has executed.
var executed_through: u64 = 0;
/// Set once the fake has reported `VK_ERROR_DEVICE_LOST`: the GPU is gone, so nothing is still using what the port frees.
var dead: bool = false;

/// Runs the submissions whose serial the timeline has reached, in order.
fn syncExecute() void {
    var i: usize = 0;
    while (i < queued_len) {
        if (queued[i].serial > config.counter_value) {
            i += 1;
            continue;
        }
        for (queued[i].cmds[0..queued[i].n]) |idx| {
            execute(&cmds[idx]);
            cmds[idx].inflight = false;
        }
        executed_through = @max(executed_through, queued[i].serial);
        queued_len -= 1;
        std.mem.copyForwards(Queued, queued[i..queued_len], queued[i + 1 .. queued_len + 1]);
    }
}

/// Whether a submission that has not executed yet uses the buffer (destroying it then is a violation, unless the GPU is gone).
fn busy(b: Buf) bool {
    return b.inflight > executed_through and !dead;
}

const Buf = struct {
    /// The serial of the last submission that uses it.
    inflight: u64 = 0,
    used: bool = false,
    bound: bool = false,
    size: u64 = 0,
    usage: u32 = 0,
    mem: usize = 0,
    offset: u64 = 0,
};

const Op = union(enum) {
    copy: struct { src: usize, dst: usize, src_offset: u64, dst_offset: u64, size: u64 },
    fill: struct { dst: usize, offset: u64, size: u64, value: u32 },
    barrier: struct { count: u32, first: vc.VkMemoryBarrier2 },
};

const Cmd = struct {
    inflight: bool = false,
    used: bool = false,
    state: enum { initial, recording, executable } = .initial,
    ops: std.ArrayList(Op) = .empty,
};

var mems: [64]Mem = @splat(.{});
var bufs: [256]Buf = @splat(.{});
var cmds: [64]Cmd = @splat(.{});

fn memoryIndex(m: vc.VkDeviceMemory) usize {
    return (@intFromPtr(m) - memory_tag) / 8;
}

fn bufferIndex(b: vc.VkBuffer) usize {
    return (@intFromPtr(b) - buffer_tag) / 8;
}

fn cmdIndex(cmd: vc.VkCommandBuffer) usize {
    return (@intFromPtr(cmd) - cmd_tag) / 8;
}

/// Counts a fallible call and says whether to fail it.
fn failNow() bool {
    const n = seen.counted_calls;
    seen.counted_calls += 1;
    if (config.fail_at) |k| {
        if (k == n) {
            seen.failed_a_call = true;
            if (config.fail_result == vc.VK_ERROR_DEVICE_LOST) dead = true;
            return true;
        }
    }
    return false;
}

fn checkRange(r: vc.VkMappedMemoryRange) void {
    const m = mems[memoryIndex(r.memory)];
    const size = if (r.size == vc.VK_WHOLE_SIZE) 0 else r.size;
    if (!m.mapped or r.offset + size > m.data.len) seen.violations += 1;
}

fn bufferBytes(i: usize, offset: u64, size: u64) ?[]u8 {
    const b = bufs[i];
    if (!b.used or !b.bound or offset + size > b.size) return null;
    return mems[b.mem].data[@intCast(b.offset + offset)..][0..@intCast(size)];
}

fn execute(cmd: *Cmd) void {
    if (cmd.state != .executable) seen.violations += 1;
    for (cmd.ops.items) |op| switch (op) {
        .copy => |cp| {
            const src = bufferBytes(cp.src, cp.src_offset, cp.size);
            const dst = bufferBytes(cp.dst, cp.dst_offset, cp.size);
            if (src == null or dst == null or cp.size == 0 or cp.src == cp.dst or
                bufs[cp.src].usage & vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT == 0 or bufs[cp.dst].usage & vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT == 0)
            {
                seen.violations += 1;
                continue;
            }
            @memcpy(dst.?, src.?);
            seen.copies += 1;
        },
        .fill => |f| {
            const dst = bufferBytes(f.dst, f.offset, f.size) orelse {
                seen.violations += 1;
                continue;
            };
            if (f.size % 4 != 0 or f.offset % 4 != 0) seen.violations += 1;
            for (dst) |*byte| byte.* = @truncate(f.value);
            seen.fills += 1;
        },
        .barrier => |b| {
            seen.barrier_calls += 1;
            seen.memory_barriers += b.count;
            seen.last_barrier_src_stage = b.first.srcStageMask;
            seen.last_barrier_dst_stage = b.first.dstStageMask;
            if (b.first.dstStageMask == vc.VK_PIPELINE_STAGE_2_HOST_BIT) seen.host_barriers += 1;
        },
    };
}

/// The bytes the GPU would see in the Vulkan buffer in slot `index` (slots are handed out lowest first), or null if the slot is
/// free or unbound.
pub fn bufferContents(index: usize) ?[]u8 {
    return bufferBytes(index, 0, bufs[index].size);
}
