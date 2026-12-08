//! Instance, adapter, device and queue against `fake_vk.zig`'s software Vulkan, plus one test against the system's real loader
//! (which skips when there is none): selection over several devices, the rejection paths of `requestDevice`, the callback-mode
//! rules, device loss, and teardown in every order with the leak check on.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const adapter_mod = @import("adapter.zig");
const instance_mod = @import("instance.zig");
const vk_instance = @import("vulkan/instance.zig");
const vk_adapter = @import("vulkan/adapter.zig");
const vk_device = @import("vulkan/device.zig");
const device_mod = @import("device.zig");
const fake = @import("vulkan/fake_vk.zig");
const port = @import("port.zig");
const ext = @import("ext.zig");
const errors_mod = @import("errors.zig");
const gpu = @import("fake/gpu.zig");

const t = std.testing;
const vc = vk.c;
const Instance = instance_mod.Instance;
const Adapter = adapter_mod.Adapter;
const Device = device_mod.Device;

const process = c.WGPUCallbackMode_AllowProcessEvents;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;

/// A fake physical device named `name`, of type `device_type`.
pub fn fakeDevice(name: []const u8, device_type: vc.VkPhysicalDeviceType) fake.Device {
    var d: vk_adapter.Description = .{ .device_type = device_type };
    d.limits.timestampPeriod = 52.083;
    vk_adapter.setName(&d, name);
    return .{ .desc = d };
}

/// A discrete GPU named `name`: the device of a test that needs one and does not care which.
pub fn discreteDevice(name: []const u8) fake.Device {
    return fakeDevice(name, vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
}

pub fn newInstance() !*Instance {
    return Instance.create(std.heap.page_allocator, true, fake.source(), .{});
}

/// Records one adapter request.
pub const AdapterResult = struct {
    calls: usize = 0,
    status: c.WGPURequestAdapterStatus = 0,
    adapter: c.WGPUAdapter = null,
    text: [256]u8 = undefined,
    text_len: usize = 0,

    pub fn onResult(status: c.WGPURequestAdapterStatus, adapter: c.WGPUAdapter, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *AdapterResult = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = status;
        self.adapter = adapter;
        self.text_len = msg.length;
        @memcpy(self.text[0..msg.length], msg.data[0..msg.length]);
    }

    pub fn info(self: *AdapterResult, mode: c.WGPUCallbackMode) c.WGPURequestAdapterCallbackInfo {
        return .{ .mode = mode, .callback = onResult, .userdata1 = self };
    }

    pub fn message(self: *const AdapterResult) []const u8 {
        return self.text[0..self.text_len];
    }

    pub fn adapterPtr(self: *const AdapterResult) *Adapter {
        return object.cast(Adapter, self.adapter, "test");
    }
};

/// Called from inside every uncaptured-error and device-lost callback `DeviceResult` receives, so a test can check what the port
/// holds while a callback runs. Tests that set it clear it again.
pub var callback_probe: ?*const fn () void = null;

/// Records one device request, loss reports and uncaptured errors.
pub const DeviceResult = struct {
    calls: usize = 0,
    status: c.WGPURequestDeviceStatus = 0,
    device: c.WGPUDevice = null,
    text: [256]u8 = undefined,
    text_len: usize = 0,
    lost_calls: usize = 0,
    lost_device: c.WGPUDevice = null,
    lost_reason: c.WGPUDeviceLostReason = 0,
    lost_text: [256]u8 = undefined,
    lost_len: usize = 0,
    errors: usize = 0,
    error_text: [256]u8 = undefined,
    error_len: usize = 0,

    pub fn onResult(status: c.WGPURequestDeviceStatus, device: c.WGPUDevice, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *DeviceResult = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = status;
        self.device = device;
        self.text_len = msg.length;
        @memcpy(self.text[0..msg.length], msg.data[0..msg.length]);
    }

    pub fn onLost(device: [*c]const c.WGPUDevice, reason: c.WGPUDeviceLostReason, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *DeviceResult = @ptrCast(@alignCast(ud1.?));
        if (callback_probe) |f| f();
        self.lost_calls += 1;
        self.lost_device = device.*;
        self.lost_reason = reason;
        self.lost_len = msg.length;
        @memcpy(self.lost_text[0..msg.length], msg.data[0..msg.length]);
    }

    pub fn onError(_: [*c]const c.WGPUDevice, _: c.WGPUErrorType, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *DeviceResult = @ptrCast(@alignCast(ud1.?));
        if (callback_probe) |f| f();
        self.errors += 1;
        self.error_len = msg.length;
        @memcpy(self.error_text[0..msg.length], msg.data[0..msg.length]);
    }

    pub fn info(self: *DeviceResult, mode: c.WGPUCallbackMode) c.WGPURequestDeviceCallbackInfo {
        return .{ .mode = mode, .callback = onResult, .userdata1 = self };
    }

    pub fn descriptor(self: *DeviceResult, lost_mode: ?c.WGPUCallbackMode) c.WGPUDeviceDescriptor {
        return .{
            .deviceLostCallbackInfo = if (lost_mode) |m| .{ .mode = m, .callback = onLost, .userdata1 = self } else .{},
            .uncapturedErrorCallbackInfo = .{ .callback = onError, .userdata1 = self },
        };
    }

    pub fn message(self: *const DeviceResult) []const u8 {
        return self.text[0..self.text_len];
    }

    pub fn devicePtr(self: *const DeviceResult) *Device {
        return object.cast(Device, self.device, "test");
    }
};

/// An instance, an adapter chosen by `.{}` and a device on it, each with one reference.
pub const Stack = struct {
    inst: *Instance,
    adapter: *Adapter,
    device: *Device,
    dev_result: DeviceResult = .{},

    pub fn init(self: *Stack, lost_mode: ?c.WGPUCallbackMode) !void {
        self.dev_result = .{};
        self.inst = try newInstance();
        errdefer self.inst.releasePublic();
        var ar: AdapterResult = .{};
        _ = self.inst.requestAdapter(null, ar.info(process));
        self.inst.processEvents();
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        self.adapter = ar.adapterPtr();
        errdefer object.release(self.adapter);
        const desc = self.dev_result.descriptor(lost_mode);
        _ = self.adapter.requestDevice(&desc, self.dev_result.info(process));
        self.inst.processEvents();
        try eq(c.WGPURequestDeviceStatus_Success, self.dev_result.status);
        self.device = self.dev_result.devicePtr();
    }
};

/// The two ways the Vulkan queue answers `completed` and `wait`, which the serial and loss tests run on: the timeline semaphore
/// (false) and the Vulkan 1.1 path's fences (true).
pub const queue_paths = [_]bool{ false, true };

/// Opens the next devices on the 1.1 path (`fallback`), on the 1.3 path, or (null) as `WGZ_VK_FORCE_1_1` says.
pub fn usePath(fallback: ?bool) void {
    vk_device.force_fallback = fallback;
}

/// Submits `n` empty command buffers to `device`'s queue: `n` serials.
pub fn submitEmpty(device: *Device, n: usize) void {
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);
    for (0..n) |_| {
        const enc = port.wgpuDeviceCreateCommandEncoder(dev, null);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
        port.wgpuCommandEncoderRelease(enc);
    }
}

/// Checks that the device took the queue path `fallback` names and used none of the other's objects or calls.
fn expectPath(device: *Device, fallback: bool) !void {
    try t.expectEqual(fallback, device.hal.vulkan.fallback);
    try t.expectEqual(!fallback, fake.seen.timeline_semaphore_created);
    try t.expectEqual(fallback, fake.seen.fence_creates != 0);
    if (fallback) try t.expectEqual(@as(u32, 0), fake.seen.timeline_calls);
}

// ---------------------------------------------------------------- instance

test "an instance whose loader lacks an entry point answers Unavailable and still tears down" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .hidden = &.{"vkCreateInstance"} });
    const inst = try newInstance();
    var r: AdapterResult = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
    try t.expectEqualStrings("the Vulkan loader lacks vkCreateInstance", r.message());
    inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
}

test "a 1.0 loader, one without vkEnumerateInstanceVersion and a failing vkCreateInstance each give a reason; a 1.1 loader comes up" {
    fake.reset(.{ .instance_version = vk.makeVersion(1, 0, 0) });
    var inst = try newInstance();
    var r: AdapterResult = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try t.expectEqualStrings("the Vulkan loader is version 1.0, 1.1 is needed", r.message());
    inst.releasePublic();

    fake.reset(.{ .hidden = &.{"vkEnumerateInstanceVersion"} });
    inst = try newInstance();
    r = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try t.expectEqualStrings("the Vulkan loader is version 1.0, 1.1 is needed", r.message());
    inst.releasePublic();

    fake.reset(.{ .instance_version = vk.makeVersion(1, 1, 0), .devices = &.{discreteDevice("gpu")} });
    inst = try newInstance();
    r = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try eq(c.WGPURequestAdapterStatus_Success, r.status);
    object.release(r.adapterPtr());
    inst.releasePublic();

    fake.reset(.{ .create_instance = vc.VK_ERROR_INCOMPATIBLE_DRIVER });
    inst = try newInstance();
    r = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
    try t.expectEqualStrings("vkCreateInstance failed: Unknown", r.message());
    inst.releasePublic();

    fake.reset(.{ .hidden = &.{"vkEnumeratePhysicalDevices"} });
    inst = try newInstance();
    r = .{};
    _ = inst.requestAdapter(null, r.info(process));
    inst.processEvents();
    try t.expectEqualStrings("the Vulkan instance lacks vkEnumeratePhysicalDevices", r.message());
    inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
}

test "the instance enables the surface and debug extensions the loader offers" {
    fake.reset(.{});
    const inst = try newInstance();
    defer inst.releasePublic();
    try t.expect(fake.seen.hasInstanceExtension("VK_KHR_surface"));
    try t.expect(fake.seen.hasInstanceExtension("VK_EXT_debug_utils"));
    try t.expect(!fake.seen.hasInstanceExtension("VK_KHR_win32_surface")); // the loader did not offer it
}

test "WGZ_VK_VALIDATION asks for the validation layer and routes its messages to the log" {
    // Asked for and offered: the layer is enabled and a messenger made, then destroyed with the instance.
    fake.reset(.{ .validation_layer = true });
    var inst = try Instance.create(std.heap.page_allocator, true, fake.source(), .{ .vulkan = true });
    try t.expectEqual(@as(u32, 1), fake.seen.enabled_layer_count);
    try t.expectEqual(@as(i32, 1), fake.seen.live_messengers);
    inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_messengers);
    // Not asked for: not enabled even though offered. Asked for but not installed: nothing is enabled.
    inst = try Instance.create(std.heap.page_allocator, true, fake.source(), .{});
    try t.expectEqual(@as(u32, 0), fake.seen.enabled_layer_count);
    inst.releasePublic();
    fake.reset(.{});
    inst = try Instance.create(std.heap.page_allocator, true, fake.source(), .{ .vulkan = true });
    try t.expectEqual(@as(u32, 0), fake.seen.enabled_layer_count);
    try t.expectEqual(@as(i32, 0), fake.seen.live_messengers);
    inst.releasePublic();
}

test "a process-events callback waits for processEvents and a spontaneous one fires inline" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var queued: AdapterResult = .{};
    const f1 = inst.requestAdapter(null, queued.info(process));
    try t.expectEqual(@as(usize, 0), queued.calls);
    inst.processEvents();
    try t.expectEqual(@as(usize, 1), queued.calls);
    inst.processEvents();
    try t.expectEqual(@as(usize, 1), queued.calls);
    var inline_: AdapterResult = .{};
    const f2 = inst.requestAdapter(null, inline_.info(spontaneous));
    try t.expectEqual(@as(usize, 1), inline_.calls);
    try t.expect(f2.id > f1.id);
    object.release(queued.adapterPtr());
    object.release(inline_.adapterPtr());
}

test "requestAdapter takes the best device, honours low power and fallback, and refuses other backends" {
    fake.reset(.{ .devices = &.{
        fakeDevice("cpu", vc.VK_PHYSICAL_DEVICE_TYPE_CPU),
        fakeDevice("igpu", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU),
        fakeDevice("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU),
    } });
    const inst = try newInstance();
    defer inst.releasePublic();

    var r: AdapterResult = .{};
    _ = inst.requestAdapter(null, r.info(spontaneous));
    try t.expectEqualStrings("dgpu", r.adapterPtr().hal.vulkan.desc.name());
    object.release(r.adapterPtr());

    r = .{};
    _ = inst.requestAdapter(&.{ .powerPreference = c.WGPUPowerPreference_LowPower }, r.info(spontaneous));
    try t.expectEqualStrings("igpu", r.adapterPtr().hal.vulkan.desc.name());
    object.release(r.adapterPtr());

    r = .{};
    _ = inst.requestAdapter(&.{ .forceFallbackAdapter = 1, .backendType = c.WGPUBackendType_Vulkan }, r.info(spontaneous));
    try t.expectEqualStrings("cpu", r.adapterPtr().hal.vulkan.desc.name());
    object.release(r.adapterPtr());

    r = .{};
    _ = inst.requestAdapter(&.{ .backendType = c.WGPUBackendType_Metal }, r.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
    try t.expect(r.adapter == null);
    try t.expectEqualStrings("the Metal backend is not available; the port was built with " ++ @import("hal.zig").built_with, r.message());
}

test "an instance whose sources name no backend answers every request with Unavailable and says so" {
    fake.reset(.{ .devices = &.{fakeDevice("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try Instance.create(std.heap.page_allocator, true, .{}, .{});
    defer inst.releasePublic();
    for ([_]c.WGPUBackendType{ c.WGPUBackendType_Undefined, c.WGPUBackendType_Vulkan }) |backend| {
        var r: AdapterResult = .{};
        _ = inst.requestAdapter(&.{ .backendType = backend }, r.info(spontaneous));
        try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
        try t.expectEqualStrings("the Vulkan backend was not brought up", r.message());
    }
    try t.expect(inst.backends.createSurface(null) == null);
}

test "requestAdapter says Unavailable when no device is accepted or a fallback is forced and none is a CPU" {
    var old = fakeDevice("old", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    old.desc.features.depth_bias_clamp = false;
    fake.reset(.{ .devices = &.{ old, fakeDevice("dgpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU) } });
    var inst = try newInstance();
    var r: AdapterResult = .{};
    _ = inst.requestAdapter(&.{ .forceFallbackAdapter = 1 }, r.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
    try t.expectEqualStrings("no software adapter (a CPU device type)", r.message());
    r = .{};
    _ = inst.requestAdapter(null, r.info(spontaneous));
    try t.expectEqualStrings("dgpu", r.adapterPtr().hal.vulkan.desc.name());
    object.release(r.adapterPtr());
    inst.releasePublic();

    var no_gfx = fakeDevice("compute-only", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    no_gfx.graphics = false;
    fake.reset(.{ .devices = &.{no_gfx} });
    inst = try newInstance();
    defer inst.releasePublic();
    r = .{};
    _ = inst.requestAdapter(null, r.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Unavailable, r.status);
    try t.expectEqualStrings("compute-only cannot run the port: it has no queue family with graphics and compute", r.message());
}

test "a Vulkan 1.1 device is read without a 1.2 or 1.3 call and accepted, and its device enables no 1.2 or 1.3 structure" {
    var v11 = discreteDevice("v11");
    v11.desc.api_version = vk.makeVersion(1, 1, 128);
    v11.desc.features.uniform_buffer_standard_layout = false;
    v11.desc.memory.memoryHeaps[0].size = 3 << 30;
    @memcpy(v11.desc.driver_name[0..3], "drv");
    fake.reset(.{ .devices = &.{v11} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var r: AdapterResult = .{};
    _ = inst.requestAdapter(null, r.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Success, r.status);
    const a = r.adapterPtr();
    defer object.release(a);
    var dr: DeviceResult = .{};
    const desc = dr.descriptor(null);
    _ = a.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    const dev = dr.devicePtr();
    defer object.release(dev);
    try t.expect(dev.hal.vulkan.fallback);
    // A structure of Vulkan 1.2 or 1.3 on a 1.1 device is a violation of the fake's; none is chained, so nothing is enabled.
    inline for (.{ "timeline_semaphore_enabled", "uniform_standard_layout_enabled", "dynamic_rendering_enabled", "synchronization2_enabled", "maintenance4_enabled", "robust_image_access_enabled", "demote_enabled", "zero_init_workgroup_enabled" }) |name| {
        try t.expect(!@field(fake.seen, name));
    }
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    // What it read: the version, no driver name (a 1.2 structure), the largest heap for the buffer size, one-sample integer targets.
    const read = &inst.adapters[0].vulkan.desc;
    try t.expectEqual(vk.makeVersion(1, 1, 128), read.api_version);
    try t.expectEqualStrings("", std.mem.sliceTo(&read.driver_name, 0));
    try t.expectEqual(@as(u64, 3 << 30), read.max_buffer_size);
    try t.expectEqual(@as(vc.VkSampleCountFlags, vc.VK_SAMPLE_COUNT_1_BIT), read.sample_counts.integer_color);
    try t.expect(!read.features.uniform_buffer_standard_layout);
}

test "a 1.2 or 1.3 call on a 1.3 device that took the 1.1 path is a violation, as it enabled none of their features" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
        var s: Stack = undefined;
        try s.init(null);
        const dev = &s.device.hal.vulkan;
        const before = gpu.log.violations;
        _ = dev.fns.vkQueueSubmit2.?(dev.queue, 0, &.{}, null); // synchronization2
        var value: u64 = 0;
        _ = dev.fns.vkGetSemaphoreCounterValue.?(dev.handle, dev.timeline, &value); // timelineSemaphore
        try t.expectEqual(@as(u32, if (fallback) 2 else 0), gpu.log.violations - before);
        gpu.log.violations = before;
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
}

test "a module's 1.1 words are what a device on the 1.1 path makes, which enables no demote; its words are what a 1.3 device makes" {
    const abi = @import("shader_abi");
    const ct = @import("compute_tests.zig");
    // `words` declare DemoteToHelperInvocation (5379), as the 1.3 path's words of a shader with `discard` do; the 1.1 words do not.
    const words = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1, (2 << 16) | 17, 5379 };
    const words_1_1 = [_]u32{ 0x07230203, 0x00010300, 0, 8, 0, (2 << 16) | 17, 1 };
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", c.WGPUShaderStage_Compute, .{ 1, 1, 1 }, &.{})};
    const refl: abi.WgzShaderReflection = .{ .chain = .{ .next = null, .sType = abi.s_type_reflection }, .version = abi.abi_version, .entry_point_count = 1, .entry_points = &entries };
    var v11: abi.WgzShaderSourceSPIRV11 = .{ .chain = .{ .next = @constCast(&refl.chain), .sType = abi.s_type_spirv_1_1 }, .code_size = words_1_1.len, .code = &words_1_1 };
    var spirv: c.WGPUShaderSourceSPIRV = .{ .chain = .{ .next = &v11.chain, .sType = c.WGPUSType_ShaderSourceSPIRV }, .codeSize = words.len, .code = &words };
    const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &spirv.chain };
    for ([_]bool{ true, false }) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{discreteDevice("gpu")} });
        var s: Stack = undefined;
        try s.init(null);
        defer {
            object.release(s.device);
            object.release(s.adapter);
            s.inst.releasePublic();
        }
        try t.expectEqual(!fallback, fake.seen.demote_enabled);
        const m = port.wgpuDeviceCreateShaderModule(object.handleOf(c.WGPUDevice, s.device), &desc);
        defer port.wgpuShaderModuleRelease(m);
        try t.expectEqual(if (fallback) words_1_1.len else words.len, fake.seen.last_shader_words);
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
        if (!fallback) continue;
        // Words that demote, on a device that enabled no demote, are what the fake refuses.
        spirv.chain.next = @constCast(&refl.chain);
        defer spirv.chain.next = &v11.chain;
        port.wgpuShaderModuleRelease(port.wgpuDeviceCreateShaderModule(object.handleOf(c.WGPUDevice, s.device), &desc));
        try t.expectEqual(@as(u32, 1), gpu.log.violations);
        gpu.log.violations = 0;
    }
}

test "the adapter reports its description, info, only the features it has and the Vulkan timestamp period" {
    var d = fakeDevice("Intel(R) Arc(TM) 140T", vc.VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU);
    d.desc.vendor_id = 0x8086;
    d.desc.device_id = 0x7D51;
    d.desc.limits.maxImageDimension2D = 32768;
    fake.reset(.{ .devices = &.{d} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var r: AdapterResult = .{};
    _ = inst.requestAdapter(null, r.info(spontaneous));
    const a = r.adapterPtr();
    defer object.release(a);
    try t.expectEqualStrings("Intel(R) Arc(TM) 140T", a.hal.vulkan.desc.name());
    try t.expectEqual(@as(u32, 32768), a.limits.maxTextureDimension2D);
    try t.expect(!a.hasFeature(c.WGPUFeatureName_TimestampQuery));
    try t.expect(!a.hasFeature(c.WGPUFeatureName_TextureCompressionBC));
    const info = try adapter_mod.fillInfo(t.allocator, a.hal.identity());
    defer adapter_mod.freeInfo(t.allocator, info);
    try t.expectEqual(@as(u32, 0x8086), info.vendorID);
    try t.expectEqual(@as(c.WGPUAdapterType, c.WGPUAdapterType_IntegratedGPU), info.adapterType);
}

// ---------------------------------------------------------------- device

test "requestDevice makes a device with a timeline semaphore, the 1.3 features and the adapter's queue family" {
    usePath(false); // a 1.3 device on its own path; "a Vulkan 1.1 device is read ..." is the 1.1 path's counterpart
    defer usePath(null);
    var d = fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.queue_family = 2;
    d.desc.has_swapchain = true;
    fake.reset(.{ .devices = &.{d} });
    var s: Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    try t.expect(fake.seen.timeline_semaphore_created);
    try t.expect(fake.seen.timeline_semaphore_enabled);
    try t.expect(fake.seen.dynamic_rendering_enabled);
    try t.expect(fake.seen.synchronization2_enabled);
    try t.expect(fake.seen.maintenance4_enabled);
    // what the SPIR-V from the WGSL front end relies on (`spirv-emitter.md`, "What the port's device must enable")
    try t.expect(fake.seen.uniform_standard_layout_enabled);
    try t.expect(fake.seen.robust_image_access_enabled);
    try t.expect(fake.seen.demote_enabled);
    try t.expect(fake.seen.zero_init_workgroup_enabled);
    const core = fake.seen.core_features;
    try t.expect(core.robustBufferAccess != 0 and core.shaderStorageImageExtendedFormats != 0 and core.shaderStorageImageWriteWithoutFormat != 0 and core.sampleRateShading != 0);
    try t.expectEqual(@as(u32, 2), fake.seen.device_queue_family);
    try t.expectEqual(@as(u32, 1), fake.seen.device_extension_count); // VK_KHR_swapchain
    try t.expectEqual(@as(i32, 1), fake.seen.live_devices);
    try t.expectEqual(adapter_mod.defaultLimits(), s.device.limits);
    try t.expect(!s.device.adapter.hasFeature(c.WGPUFeatureName_TimestampQuery));
}

test "a device leaves the optional features off where the adapter lacks them" {
    var d = fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.features.shader_storage_image_extended_formats = false;
    d.desc.features.shader_storage_image_write_without_format = false;
    d.desc.features.sample_rate_shading = false;
    d.desc.features.sampler_anisotropy = false;
    fake.reset(.{ .devices = &.{d} });
    var s: Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    const core = fake.seen.core_features;
    try t.expect(core.robustBufferAccess != 0); // required, so always on
    try t.expect(core.shaderStorageImageExtendedFormats == 0 and core.shaderStorageImageWriteWithoutFormat == 0 and core.sampleRateShading == 0 and core.samplerAnisotropy == 0);
}

test "a device on an adapter without a swapchain extension enables none" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    try t.expectEqual(@as(u32, 0), fake.seen.device_extension_count);
}

test "several devices can share an adapter" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: Stack = undefined;
    try s.init(null);
    var second: DeviceResult = .{};
    const desc = second.descriptor(null);
    _ = s.adapter.requestDevice(&desc, second.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, second.status);
    try t.expect(second.device != s.dev_result.device);
    try t.expectEqual(@as(i32, 2), fake.seen.live_devices);
    object.release(second.devicePtr());
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
}

test "requestDevice with no descriptor uses the defaults" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    var dr: DeviceResult = .{};
    _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    object.release(dr.devicePtr());
    object.release(ar.adapterPtr());
    inst.releasePublic();
}

test "requestDevice grants a feature the adapter reports and the device has it" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    defer object.release(a);
    a.features.insert(.timestamp_query); // no slice reports a feature yet, so this adapter is given one
    try t.expect(a.hasFeature(c.WGPUFeatureName_TimestampQuery));
    var dr: DeviceResult = .{};
    var desc = dr.descriptor(null);
    const feats = [_]c.WGPUFeatureName{c.WGPUFeatureName_TimestampQuery};
    desc.requiredFeatureCount = 1;
    desc.requiredFeatures = &feats;
    _ = a.requestDevice(&desc, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    const d = dr.devicePtr();
    defer object.release(d);
    try t.expect(d.features.contains(.timestamp_query));
    try t.expectEqual(@as(usize, 1), d.features.count());
}

test "requestDevice grants a wgz feature the adapter reports, and the device answers it by its value" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    defer object.release(a);
    a.features.insert(.binding_arrays); // no native slice has landed, so this adapter is given one
    const value = @backingInt(adapter_mod.Feature.binding_arrays);
    try t.expect(a.hasFeature(value));
    var dr: DeviceResult = .{};
    var desc = dr.descriptor(null);
    const feats = [_]c.WGPUFeatureName{value};
    desc.requiredFeatureCount = 1;
    desc.requiredFeatures = &feats;
    _ = a.requestDevice(&desc, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    const d = dr.devicePtr();
    defer object.release(d);
    try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(object.handleOf(c.WGPUDevice, d), value));
    try t.expectEqual(@as(u32, 0), port.wgpuDeviceHasFeature(object.handleOf(c.WGPUDevice, d), @backingInt(adapter_mod.Feature.immediates)));
}

test "requestDevice rejects a feature the adapter lacks, with a message" {
    // A device whose push constants hold less than 64 bytes has no immediates.
    var dev = fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    dev.desc.limits.maxPushConstantsSize = 60;
    fake.reset(.{ .devices = &.{dev} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    defer object.release(a);
    const wgz_native = @backingInt(adapter_mod.Feature.binding_arrays);
    const wgz_web = @backingInt(adapter_mod.Feature.immediates);
    for ([_]c.WGPUFeatureName{ c.WGPUFeatureName_TimestampQuery, c.WGPUFeatureName_TextureCompressionBC, 0xbeef, wgz_native, wgz_web }) |f| {
        try t.expect(!a.hasFeature(f));
        var dr: DeviceResult = .{};
        var desc = dr.descriptor(null);
        const feats = [_]c.WGPUFeatureName{f};
        desc.requiredFeatureCount = 1;
        desc.requiredFeatures = &feats;
        _ = a.requestDevice(&desc, dr.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Error, dr.status);
        try t.expect(dr.device == null);
        try t.expect(std.mem.indexOf(u8, dr.message(), "is not supported by this adapter") != null);
    }
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
}

test "requestDevice rejects a limit beyond the adapter's, naming it, and accepts one within" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    defer object.release(a);

    var limits = a.limits; // the adapter's own limits are always grantable
    var dr: DeviceResult = .{};
    var desc = dr.descriptor(null);
    desc.requiredLimits = &limits;
    _ = a.requestDevice(&desc, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    try t.expectEqual(a.limits.maxBindGroups, dr.devicePtr().limits.maxBindGroups);
    object.release(dr.devicePtr());

    limits.maxStorageBuffersPerShaderStage += 1;
    dr = .{};
    desc = dr.descriptor(null);
    desc.requiredLimits = &limits;
    _ = a.requestDevice(&desc, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Error, dr.status);
    try t.expectEqualStrings("required limit maxStorageBuffersPerShaderStage is better than the adapter supports", dr.message());
}

test "a failing vkCreateDevice ends the request with Error and leaves nothing behind" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .create_device = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY });
    const inst = try newInstance();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    var dr: DeviceResult = .{};
    _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Error, dr.status);
    try t.expectEqualStrings("cannot create the device: OutOfDeviceMemory", dr.message());
    object.release(ar.adapterPtr());
    inst.releasePublic();
}

test "a device whose entry point is missing is not created" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .hidden = &.{"vkCreateSemaphore"} });
    const inst = try newInstance();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    var dr: DeviceResult = .{};
    _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Error, dr.status);
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
    object.release(ar.adapterPtr());
    inst.releasePublic();
}

test "the queue is the device's: GetQueue adds a device reference and the timestamp period comes from Vulkan" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: Stack = undefined;
    try s.init(null);
    const before = s.device.object.refs.load(.monotonic);
    const queue = port.wgpuDeviceGetQueue(object.handleOf(c.WGPUDevice, s.device));
    try t.expectEqual(before + 1, s.device.object.refs.load(.monotonic));
    try t.expect(object.cast(device_mod.Queue, queue, "test").device() == s.device);
    try t.expectEqual(@as(f32, 52.083), port.wgpuQueueGetTimestampPeriod(queue));
    port.wgpuQueueRelease(queue);
    try t.expectEqual(before, s.device.object.refs.load(.monotonic));
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
}

test "a device destroyed while an empty submission has not retired frees it: it held no reference to wait for" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
    var s: Stack = undefined;
    try s.init(null);
    const dev = object.handleOf(c.WGPUDevice, s.device);
    const queue = port.wgpuDeviceGetQueue(dev);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuQueueRelease(queue);
    try t.expect(s.device.sub_head != null);
    object.release(s.device); // the last reference: the device waits for the GPU and goes
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
}

test "releasing the instance, adapter, device and queue in any order frees everything" {
    // 24 orders, decoded from a factorial number: pick the k-th of the remaining handles each time.
    for (0..24) |code| {
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
        var s: Stack = undefined;
        try s.init(null);
        const queue = port.wgpuDeviceGetQueue(object.handleOf(c.WGPUDevice, s.device));
        var remaining = [_]u8{ 0, 1, 2, 3 };
        var left: usize = 4;
        var rest = code;
        while (left > 0) : (left -= 1) {
            const pick = rest % left;
            rest /= left;
            switch (remaining[pick]) {
                0 => s.inst.releasePublic(),
                1 => object.release(s.adapter),
                2 => object.release(s.device),
                else => port.wgpuQueueRelease(queue),
            }
            remaining[pick] = remaining[left - 1];
        }
        try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
        try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
        try t.expectEqual(@as(i32, 0), fake.seen.live_semaphores);
    }
}

// ---------------------------------------------------------------- errors, serials and loss

test "an uncaptured error reaches the descriptor's callback synchronously and stops after the device is lost" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_TIMEOUT });
    var s: Stack = undefined;
    try s.init(c.WGPUCallbackMode_AllowProcessEvents);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    s.device.fail(.validation, "wgpuDeviceCreateBuffer", "size {d} is not valid", .{3});
    try t.expectEqual(@as(usize, 1), s.dev_result.errors);
    try t.expectEqualStrings("In wgpuDeviceCreateBuffer: size 3 is not valid", s.dev_result.error_text[0..s.dev_result.error_len]);
    s.device.submitted = 1;
    s.device.hang_timeout_ms = 1;
    _ = s.device.poll(true);
    try t.expect(s.device.isLost());
    s.device.fail(.validation, "wgpuDeviceCreateBuffer", "after loss", .{});
    try t.expectEqual(@as(usize, 1), s.dev_result.errors);
}

test "poll with nothing submitted returns true, and the serials follow what the GPU finished, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(null);
        defer {
            object.release(s.device);
            object.release(s.adapter);
            s.inst.releasePublic();
        }
        try t.expect(s.device.poll(false));
        try t.expect(s.device.poll(true));
        try t.expectEqual(@as(u32, 0), fake.seen.wait_calls);

        submitEmpty(s.device, 5);
        fake.config.counter_value = 3;
        try t.expect(!s.device.poll(false)); // retires up to 3
        try t.expectEqual(@as(u64, 3), s.device.completed);
        fake.config.counter_value = 5;
        s.inst.processEvents(); // retires up to 5 for every device of the instance
        try t.expectEqual(@as(u64, 5), s.device.completed);
        try t.expect(s.device.poll(false));
        fake.config.counter_value = 4; // never goes backwards
        _ = s.device.poll(false);
        try t.expectEqual(@as(u64, 5), s.device.completed);
        submitEmpty(s.device, 2);
        fake.config.counter_value = 7;
        try t.expect(s.device.poll(false));
        try t.expectEqual(@as(u64, 7), s.device.completed);
        try expectPath(s.device, fallback);
    }
}

test "poll(true) waits on the submitted serial with the hang timeout, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(null);
        defer {
            object.release(s.device);
            object.release(s.adapter);
            s.inst.releasePublic();
        }
        try t.expectEqual(device_mod.default_hang_timeout_ms, s.device.hang_timeout_ms);
        submitEmpty(s.device, 4);
        try t.expect(s.device.poll(true));
        try t.expectEqual(@as(u32, 1), fake.seen.wait_calls);
        try t.expectEqual(@as(u64, 4), fake.seen.wait_value);
        try t.expectEqual(@as(u64, 10_000 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
        try t.expectEqual(@as(u64, 4), s.device.completed);
        try expectPath(s.device, fallback);
    }
}

test "a submission that does not complete in the hang timeout loses the device once, with reason Unknown, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_TIMEOUT, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(c.WGPUCallbackMode_AllowProcessEvents);
        submitEmpty(s.device, 3);
        s.device.hang_timeout_ms = 5;
        try t.expect(s.device.poll(true)); // lost: nothing left that can finish
        try t.expectEqual(@as(u64, 5 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
        try t.expectEqual(@as(u64, 3), fake.seen.wait_value);
        try t.expect(s.device.isLost());
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
        try t.expectEqual(@as(c.WGPUDeviceLostReason, c.WGPUDeviceLostReason_Unknown), s.dev_result.lost_reason);
        try t.expectEqualStrings("the device hung: submission 3 did not complete within 5 ms", s.dev_result.lost_text[0..s.dev_result.lost_len]);
        try t.expect(s.device.poll(true));
        try t.expectEqual(@as(u32, 1), fake.seen.wait_calls);
        s.inst.processEvents();
        try expectPath(s.device, fallback);
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls); // no Destroyed report on top
        try t.expectEqual(@as(u32, 1), fake.seen.idle_waits); // a hung device is drained before it is destroyed (its GPU may still run)
        try t.expectEqual(@as(u32, 0), gpu.log.violations);
    }
}

test "other wait failures lose the device too, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_ERROR_DEVICE_LOST, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(c.WGPUCallbackMode_AllowSpontaneous);
        submitEmpty(s.device, 1);
        _ = s.device.poll(true);
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
        var want: [128]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&want, "the device was lost: {s} failed with DeviceLost", .{s.device.hal.callName(.wait)}), s.dev_result.lost_text[0..s.dev_result.lost_len]);
        try t.expectEqualStrings(if (fallback) "vkWaitForFences" else "vkWaitSemaphores", s.device.hal.callName(.wait));
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
}

test "a device that cannot read what the GPU finished is lost, from poll or from processEvents, on both queue paths" {
    for ([_]bool{ false, true }) |via_instance| for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(c.WGPUCallbackMode_AllowProcessEvents);
        submitEmpty(s.device, 1); // a fence is read only while its submission runs
        fake.config.counter_result = vc.VK_ERROR_DEVICE_LOST;
        if (via_instance) s.inst.processEvents() else _ = s.device.poll(false);
        s.inst.processEvents();
        try t.expect(s.device.isLost());
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
        try t.expectEqual(@as(c.WGPUDeviceLostReason, c.WGPUDeviceLostReason_Unknown), s.dev_result.lost_reason);
        try t.expect(std.mem.indexOf(u8, s.dev_result.lost_text[0..s.dev_result.lost_len], s.device.hal.callName(.completed)) != null);
        try t.expectEqualStrings(if (fallback) "vkGetFenceStatus" else "vkGetSemaphoreCounterValue", s.device.hal.callName(.completed));
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    };
}

test "a loss without a callback reports nothing but still silences errors" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_TIMEOUT });
    var s: Stack = undefined;
    try s.init(null);
    s.device.submitted = 1;
    s.device.hang_timeout_ms = 1;
    _ = s.device.poll(true);
    try t.expect(s.device.isLost());
    try t.expectEqual(@as(usize, 0), s.dev_result.lost_calls);
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
}

test "destroying a device reports Destroyed to its loss callback once: inline, from processEvents, or at instance teardown" {
    // Spontaneous: fires inside the release.
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: Stack = undefined;
    try s.init(c.WGPUCallbackMode_AllowSpontaneous);
    object.release(s.device);
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    try t.expectEqual(@as(c.WGPUDeviceLostReason, c.WGPUDeviceLostReason_Destroyed), s.dev_result.lost_reason);
    try t.expectEqual(@as(u32, 1), fake.seen.idle_waits);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);

    // Process events: queued, then fired by the pump.
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    try s.init(c.WGPUCallbackMode_AllowProcessEvents);
    object.release(s.device);
    try t.expectEqual(@as(usize, 0), s.dev_result.lost_calls);
    s.inst.processEvents();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);

    // Never pumped: the instance's teardown still reports it.
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    try s.init(c.WGPUCallbackMode_AllowProcessEvents);
    object.release(s.device);
    object.release(s.adapter);
    try t.expectEqual(@as(usize, 0), s.dev_result.lost_calls);
    s.inst.releasePublic();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
}

test "poll fires only the callbacks tagged with its device" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    var s: Stack = undefined;
    try s.init(c.WGPUCallbackMode_AllowProcessEvents);
    var other: AdapterResult = .{};
    _ = s.inst.requestAdapter(null, other.info(process)); // untagged, waits for processEvents
    object.release(s.device); // its Destroyed report is tagged with the (now gone) device, so only a full pump fires it
    try t.expectEqual(@as(usize, 0), s.dev_result.lost_calls);
    s.inst.processEvents();
    try t.expectEqual(@as(usize, 1), other.calls);
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    object.release(other.adapterPtr());
    object.release(s.adapter);
    s.inst.releasePublic();
}

// ---------------------------------------------------------------- allocation failure

/// One run of the whole stack on `parent`; a failed allocation anywhere must end in an error status and free what was made.
fn stackOn(parent: std.mem.Allocator) !void {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    inst.processEvents();
    for ([_]c.WGPUCallbackMode{ process, spontaneous }) |mode| {
        var ar: AdapterResult = .{};
        _ = inst.requestAdapter(null, ar.info(mode));
        inst.processEvents();
        if (ar.status != c.WGPURequestAdapterStatus_Success) continue;
        const a = ar.adapterPtr();
        defer object.release(a);
        var dr: DeviceResult = .{};
        const desc = dr.descriptor(spontaneous);
        _ = a.requestDevice(&desc, dr.info(mode));
        inst.processEvents();
        if (dr.status == c.WGPURequestDeviceStatus_Success) {
            const d = dr.devicePtr();
            _ = d.poll(true);
            object.release(d);
        }
    }
}

test "an allocation failure at any point ends in an error status and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        stackOn(failing.allocator()) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
        try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
        try t.expectEqual(@as(i32, 0), fake.seen.live_semaphores);
        if (!failing.has_induced_failure) break;
        try t.expect(k < 64);
    }
    try t.expect(k > 8);
}

test "a device request that cannot be queued fires with an error and frees the device it made" {
    // The adapter comes first (inline, so nothing is queued); then each allocation of the device request fails in turn,
    // including the one that grows the ready list, which is the last.
    var offset: usize = 0;
    while (offset < 8) : (offset += 1) {
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
        var failing = t.FailingAllocator.init(t.allocator, .{});
        const inst = try Instance.create(failing.allocator(), false, fake.source(), .{});
        var ar: AdapterResult = .{};
        _ = inst.requestAdapter(null, ar.info(spontaneous));
        const a = ar.adapterPtr();
        failing.fail_index = failing.alloc_index + offset;
        var dr: DeviceResult = .{};
        _ = a.requestDevice(null, dr.info(process));
        inst.processEvents();
        try t.expectEqual(@as(usize, 1), dr.calls);
        if (dr.status == c.WGPURequestDeviceStatus_Success) object.release(dr.devicePtr()) else try t.expect(dr.device == null);
        try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
        object.release(a);
        inst.releasePublic();
    }
}

const Sunk = struct {
    var level: ?std.log.Level = null;
    var text: [64]u8 = undefined;
    var len: usize = 0;
    var calls: usize = 0;

    fn sink(l: std.log.Level, msg: []const u8) void {
        level = l;
        len = msg.len;
        @memcpy(text[0..msg.len], msg);
        calls += 1;
    }
};

test "the validation layer's messages reach the sink at their severity and never abort the call" {
    const saved = vk_instance.message_sink;
    defer vk_instance.message_sink = saved;
    vk_instance.message_sink = Sunk.sink;
    Sunk.calls = 0;
    const data: vc.VkDebugUtilsMessengerCallbackDataEXT = .{ .pMessage = "layer says hi" };
    const cases = [_]struct { vc.VkDebugUtilsMessageSeverityFlagBitsEXT, std.log.Level }{
        .{ vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT, .err },
        .{ vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, .warn },
        .{ vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_INFO_BIT_EXT, .info },
        .{ vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_VERBOSE_BIT_EXT, .debug },
    };
    for (cases) |cs| {
        try t.expectEqual(@as(vc.VkBool32, 0), vk_instance.debugMessage(cs[0], 0, &data, null));
        try t.expectEqual(cs[1], Sunk.level.?);
        try t.expectEqualStrings("layer says hi", Sunk.text[0..Sunk.len]);
    }
    try t.expectEqual(@as(usize, 4), Sunk.calls);
    _ = vk_instance.debugMessage(vc.VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT, 0, null, null);
    try t.expectEqual(@as(usize, 0), Sunk.len); // no data: an empty message
}

// ---------------------------------------------------------------- pure helpers of the instance

test "WGZ_VK_VALIDATION=1 asks for the validation layer and nothing else does" {
    try t.expect(instance_mod.validationWanted("1"));
    try t.expect(!instance_mod.validationWanted("0"));
    try t.expect(!instance_mod.validationWanted(""));
    try t.expect(!instance_mod.validationWanted(null));
}

test "extension picking keeps the wanted extensions the loader offers, in order" {
    const wanted = [_][:0]const u8{ "VK_KHR_surface", "VK_KHR_win32_surface", "VK_EXT_debug_utils" };
    var offered: [3]vc.VkExtensionProperties = .{ .{}, .{}, .{} };
    @memcpy(offered[0].extensionName[0.."VK_EXT_debug_utils".len], "VK_EXT_debug_utils");
    @memcpy(offered[1].extensionName[0.."VK_KHR_surface".len], "VK_KHR_surface");
    @memcpy(offered[2].extensionName[0.."VK_KHR_xcb_surface".len], "VK_KHR_xcb_surface");
    var out: [wanted.len][*:0]const u8 = undefined;
    const got = vk_instance.pickExtensions(&offered, &wanted, &out);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("VK_KHR_surface", std.mem.span(got[0]));
    try t.expectEqualStrings("VK_EXT_debug_utils", std.mem.span(got[1]));
}

// ---------------------------------------------------------------- the real loader

test "the system loader finds a device, makes a device, polls and tears down (skips without Vulkan)" {
    const inst = try instance_mod.createSystem();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    if (ar.status != c.WGPURequestAdapterStatus_Success) {
        inst.releasePublic();
        return error.SkipZigTest;
    }
    const a = ar.adapterPtr();
    try t.expect(a.hal.vulkan.desc.name().len > 0);
    try t.expect(a.hal.vulkan.desc.api_version >= vk.required_version);
    var dr: DeviceResult = .{};
    _ = a.requestDevice(null, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Success, dr.status);
    const d = dr.devicePtr();
    try t.expect(d.poll(false));
    try t.expect(d.poll(true));
    inst.processEvents();
    try t.expect(a.limits.maxTextureDimension2D >= 8192);
    try t.expect(d.queue.timestampPeriod() >= 0);
    object.release(d);
    object.release(a);
    inst.releasePublic();
    try t.expectEqual(@as(u32, 0), vk.loaderRefs());
}

/// `expectEqual` for a translated C constant (typed `c_int`) against a value of the field's unsigned type.
pub fn eq(expected: anytype, actual: anytype) !void {
    try t.expectEqual(@as(@TypeOf(actual), @intCast(expected)), actual);
}

// ---------------------------------------------------------------- instance release, ids, locks, loss under allocation failure

test "releasing the instance with a request still queued cancels it once and frees what it carried" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    // An adapter request nobody pumped.
    var inst = try newInstance();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    try t.expectEqual(@as(usize, 0), ar.calls);
    inst.releasePublic();
    try t.expectEqual(@as(usize, 1), ar.calls);
    try eq(c.WGPURequestAdapterStatus_CallbackCancelled, ar.status);
    try t.expect(ar.adapter == null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_instances); // the adapter it carried held the instance; now both are gone

    // A device request nobody pumped: the adapter is the user's, the device it carries is freed.
    inst = try newInstance();
    ar = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    var dr: DeviceResult = .{};
    _ = a.requestDevice(null, dr.info(process));
    try t.expectEqual(@as(i32, 1), fake.seen.live_devices);
    inst.releasePublic();
    try t.expectEqual(@as(usize, 1), dr.calls);
    try eq(c.WGPURequestDeviceStatus_CallbackCancelled, dr.status);
    try t.expect(dr.device == null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
    try t.expectEqual(@as(i32, 1), fake.seen.live_instances); // the user's adapter still holds it

    // With no public reference left a new queued request cannot be pumped either: it is cancelled at once.
    var late: DeviceResult = .{};
    _ = a.requestDevice(null, late.info(process));
    try t.expectEqual(@as(usize, 1), late.calls);
    try eq(c.WGPURequestDeviceStatus_CallbackCancelled, late.status);
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
    object.release(a);
    try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
}

test "an instance released while another public reference remains keeps its queue" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    inst.public_refs.store(2, .monotonic);
    object.retain(inst);
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.releasePublic();
    try t.expectEqual(@as(usize, 0), ar.calls);
    inst.processEvents();
    try eq(c.WGPURequestAdapterStatus_Success, ar.status);
    object.release(ar.adapterPtr());
    inst.releasePublic();
}

test "a device's loss report is not fired by a new device that reuses its address" {
    // smp_allocator hands a freed slot back; the leak-checking allocators never reuse an address.
    var reused = false;
    var attempt: usize = 0;
    while (attempt < 16 and !reused) : (attempt += 1) {
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
        const inst = try Instance.create(std.heap.smp_allocator, false, fake.source(), .{});
        var ar: AdapterResult = .{};
        _ = inst.requestAdapter(null, ar.info(spontaneous));
        const a = ar.adapterPtr();
        var first: DeviceResult = .{};
        const first_desc = first.descriptor(process);
        _ = a.requestDevice(&first_desc, first.info(spontaneous));
        const first_address = @intFromPtr(first.devicePtr());
        object.release(first.devicePtr()); // queues "Destroyed", tagged with the first device
        var second: DeviceResult = .{};
        const second_desc = second.descriptor(process);
        _ = a.requestDevice(&second_desc, second.info(spontaneous));
        const d = second.devicePtr();
        if (@intFromPtr(d) == first_address) {
            reused = true;
            _ = d.poll(false);
            try t.expectEqual(@as(usize, 0), first.lost_calls); // the new device's poll is not the old one's
            try t.expectEqual(@as(usize, 0), second.lost_calls);
            inst.processEvents();
            try t.expectEqual(@as(usize, 1), first.lost_calls);
            try t.expect(first.lost_device == null);
        }
        object.release(d);
        object.release(a);
        inst.releasePublic();
    }
    if (!reused) return error.TestUnexpectedResult; // smp_allocator should hand the freed slot back; if not, this test proves nothing
}

test "a loss callback gets the live device when the device is lost and none when it is destroyed" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_TIMEOUT });
    var s: Stack = undefined;
    try s.init(c.WGPUCallbackMode_AllowProcessEvents);
    s.device.submitted = 1;
    s.device.hang_timeout_ms = 1;
    _ = s.device.poll(true);
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    try t.expect(s.dev_result.lost_device == s.dev_result.device);
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();

    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    try s.init(c.WGPUCallbackMode_AllowSpontaneous);
    object.release(s.device);
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    try t.expect(s.dev_result.lost_device == null);
    object.release(s.adapter);
    s.inst.releasePublic();
}

test "a loss callback with the zero mode is pumped like AllowProcessEvents instead of panicking" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .wait_result = vc.VK_TIMEOUT });
    var s: Stack = undefined;
    try s.init(0);
    s.device.submitted = 1;
    s.device.hang_timeout_ms = 1;
    _ = s.device.poll(true);
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
}

var lock_probe_device: ?*Device = null;
var lock_probe_instance: ?*Instance = null;
var lock_probe_hits: u32 = 0;

fn probeDeviceLock() void {
    // Inside vkWaitSemaphores: the device must be usable by other threads, so its mutex is free.
    const d = lock_probe_device orelse return;
    if (d.mutex.tryLock()) {
        d.mutex.unlock();
        lock_probe_hits += 1;
    }
}

fn probeInstanceLock() void {
    // Inside vkGetSemaphoreCounterValue, called from processEvents: the instance mutex is free (the device's is held).
    const i = lock_probe_instance orelse return;
    if (i.mutex.tryLock()) {
        i.mutex.unlock();
        lock_probe_hits += 1;
    }
}

test "poll waits for the GPU without holding the device lock, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .on_wait = probeDeviceLock, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(null);
        lock_probe_device = s.device;
        lock_probe_hits = 0;
        submitEmpty(s.device, 2);
        try t.expect(s.device.poll(true));
        try t.expectEqual(@as(u32, 1), lock_probe_hits);
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
}

test "processEvents retires a device without holding the instance lock, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
        var s: Stack = undefined;
        try s.init(null);
        submitEmpty(s.device, 1); // a fence is read only while its submission runs
        fake.config.on_counter = probeInstanceLock;
        lock_probe_instance = s.inst;
        lock_probe_hits = 0;
        s.inst.processEvents();
        try t.expectEqual(@as(u32, 1), lock_probe_hits);
        fake.config.on_counter = null;
        // The pin is dropped again: the device frees normally.
        try t.expectEqual(@as(u32, 1), s.device.object.refs.load(.monotonic));
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
        try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
        try t.expectEqual(@as(i32, 0), fake.seen.live_fences);
    }
}

test "fences are reused once their submission retired, and none is reset or destroyed while the GPU runs it" {
    usePath(true);
    defer usePath(null);
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
    var s: Stack = undefined;
    try s.init(null);
    submitEmpty(s.device, 3);
    try t.expectEqual(@as(u32, 3), fake.seen.fence_creates);
    fake.config.counter_value = 2;
    try t.expect(!s.device.poll(false));
    submitEmpty(s.device, 2); // the two retired fences are reset and submitted again
    try t.expectEqual(@as(u32, 3), fake.seen.fence_creates);
    try t.expectEqual(@as(i32, 3), fake.seen.live_fences);
    submitEmpty(s.device, 1);
    try t.expectEqual(@as(u32, 4), fake.seen.fence_creates);
    try t.expect(s.device.poll(true));
    try t.expectEqual(@as(u64, 6), s.device.completed);
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(i32, 0), fake.seen.live_fences);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}

test "on the 1.1 path a fence that cannot be made or reset fails its submission, which loses the device" {
    usePath(true);
    defer usePath(null);
    for ([_]usize{ 0, 1 }) |submitted_first| {
        fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
        var s: Stack = undefined;
        try s.init(c.WGPUCallbackMode_AllowSpontaneous);
        submitEmpty(s.device, submitted_first); // with one submitted and retired, the next takes its fence and resets it
        fake.config.fence_result = vc.VK_ERROR_OUT_OF_DEVICE_MEMORY;
        submitEmpty(s.device, 1);
        try t.expect(s.device.isLost());
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
        try t.expectEqualStrings("the device was lost: vkQueueSubmit failed with OutOfDeviceMemory", s.dev_result.lost_text[0..s.dev_result.lost_len]);
        try t.expectEqual(@as(u32, @intCast(submitted_first)), fake.seen.fence_creates);
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
        try t.expectEqual(@as(i32, 0), fake.seen.live_fences);
    }
}

/// The device whose fences `checkReuseInsideWait` reads, and what it found.
var reuse_probe_device: ?*Device = null;
var reuse_probe_free: ?usize = null;

/// Called inside `vkWaitForFences`: reads what the GPU finished, which may not reuse the fence being waited on.
fn checkReuseInsideWait() void {
    const dev = reuse_probe_device orelse return;
    fake.config.counter_value = 1; // the fence waited on is signalled
    _ = dev.hal.completed() catch unreachable;
    reuse_probe_free = dev.hal.vulkan.fences.free.items.len;
}

test "on the 1.1 path a fence being waited on is not reused until the wait is over" {
    usePath(true);
    defer usePath(null);
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false, .on_wait = checkReuseInsideWait });
    var s: Stack = undefined;
    try s.init(null);
    defer reuse_probe_device = null;
    reuse_probe_device = s.device;
    reuse_probe_free = null;
    submitEmpty(s.device, 1);
    try s.device.hal.wait(1, 1000);
    try t.expectEqual(@as(?usize, 0), reuse_probe_free); // finished, but kept while the wait was inside the driver
    try t.expectEqual(@as(u64, 1), try s.device.hal.completed());
    try t.expectEqual(@as(usize, 1), s.device.hal.vulkan.fences.free.items.len); // reused once the wait was over
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
}

/// Free fences `checkOverlappingWaits` found inside the inner wait (on serial 2, while the outer one waits on serial 1).
var overlap_free: ?usize = null;
var overlap_depth: u32 = 0;

/// Called inside `vkWaitForFences`: the outer wait starts an inner one, inside which the GPU has finished all three serials.
fn checkOverlappingWaits() void {
    const dev = reuse_probe_device orelse return;
    overlap_depth += 1;
    defer overlap_depth -= 1;
    if (overlap_depth == 1) {
        dev.hal.wait(2, 1000) catch unreachable;
        return;
    }
    fake.config.counter_value = 3;
    _ = dev.hal.completed() catch unreachable;
    overlap_free = dev.hal.vulkan.fences.free.items.len;
}

test "on the 1.1 path overlapping waits keep only the fences they wait on; every other finished fence is reused" {
    usePath(true);
    defer usePath(null);
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false, .on_wait = checkOverlappingWaits });
    var s: Stack = undefined;
    try s.init(null);
    defer reuse_probe_device = null;
    reuse_probe_device = s.device;
    overlap_free = null;
    submitEmpty(s.device, 3);
    try s.device.hal.wait(1, 1000);
    try t.expectEqual(@as(?usize, 1), overlap_free); // serial 3's fence; those of 1 and 2 were being waited on
    try t.expectEqual(@as(u64, 3), try s.device.hal.completed());
    try t.expectEqual(@as(usize, 3), s.device.hal.vulkan.fences.free.items.len);
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}

test "on the 1.1 path a wait for a serial not submitted yet answers Timeout, after waiting for the newest submission" {
    usePath(true);
    defer usePath(null);
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
    var s: Stack = undefined;
    try s.init(null);
    try t.expectError(error.Timeout, s.device.hal.wait(1, 0));
    try t.expectEqual(@as(u32, 0), fake.seen.wait_calls); // nothing to wait for
    submitEmpty(s.device, 1);
    try t.expectError(error.Timeout, s.device.hal.wait(2, 1000));
    try t.expectEqual(@as(u64, 1), fake.seen.wait_value);
    try t.expectEqual(@as(u64, 1000), fake.seen.wait_timeout_ns);
    try s.device.hal.wait(1, 0); // the fake's wait succeeded: the GPU got there
    try t.expectEqual(@as(u64, 1), try s.device.hal.completed());
    object.release(s.device);
    object.release(s.adapter);
    s.inst.releasePublic();
}

test "a loss found by processEvents is reported even when the ready list cannot grow, on both queue paths" {
    for (queue_paths) |fallback| {
        usePath(fallback);
        defer usePath(null);
        var offset: usize = 0;
        while (offset < 4) : (offset += 1) try processEventsLoss(offset);
    }
}

/// `processEvents` finds the device lost with the `offset`th allocation from there on failing. A fence is read only while its
/// submission runs, so one is in flight; the timeline is read either way.
fn processEventsLoss(offset: usize) !void {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)}, .auto_complete = false });
    var failing = t.FailingAllocator.init(t.allocator, .{});
    const inst = try Instance.create(failing.allocator(), false, fake.source(), .{});
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    const a = ar.adapterPtr();
    var dr: DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = a.requestDevice(&desc, dr.info(spontaneous));
    submitEmpty(dr.devicePtr(), 1);
    fake.config.counter_result = vc.VK_ERROR_DEVICE_LOST;
    failing.fail_index = failing.alloc_index + offset;
    inst.processEvents();
    try t.expectEqual(@as(usize, 1), dr.lost_calls);
    try t.expectEqual(@as(c.WGPUDeviceLostReason, c.WGPUDeviceLostReason_Unknown), dr.lost_reason);
    object.release(dr.devicePtr());
    object.release(a);
    inst.releasePublic();
    try t.expectEqual(@as(usize, 1), dr.lost_calls);
}

test "adapter info and limits keep the caller's nextInChain" {
    fake.reset(.{ .devices = &.{fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    defer object.release(ar.adapterPtr());
    var chain: c.WGPUChainedStruct = .{};
    var info: c.WGPUAdapterInfo = .{ .nextInChain = &chain };
    try eq(c.WGPUStatus_Success, port.wgpuAdapterGetInfo(ar.adapter, &info));
    defer port.wgpuAdapterInfoFreeMembers(info);
    try t.expect(info.nextInChain == &chain);
    try t.expect(info.device.length != 0);
    var limits: c.WGPULimits = .{ .nextInChain = &chain };
    try eq(c.WGPUStatus_Success, port.wgpuAdapterGetLimits(ar.adapter, &limits));
    try t.expect(limits.nextInChain == &chain);
    try t.expect(limits.maxBindGroups >= 4);
}

test "an adapter below WebGPU's default limits is Unavailable, naming the limit" {
    var weak = fakeDevice("weak gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    weak.desc.limits.maxImageDimension2D = 4096;
    fake.reset(.{ .devices = &.{weak} });
    const inst = try newInstance();
    defer inst.releasePublic();
    var ar: AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(spontaneous));
    try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
    try t.expectEqualStrings("weak gpu is below WebGPU's minimum for maxTextureDimension2D, so it is not a WebGPU adapter", ar.message());
}

// ---------------------------------------------------------------- wgz's own entry points (`ext.zig`)

test "require refuses a feature the device lacks in every build, and reports it where the build validates" {
    fake.reset(.{ .devices = &.{discreteDevice("gpu")} });
    var s: Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    try t.expect(!ext.require(s.device, .binding_arrays, "wgzRenderPassMultiDraw"));
    if (errors_mod.validation) {
        try t.expectEqual(@as(usize, 1), s.dev_result.errors);
        try t.expectEqualStrings("In wgzRenderPassMultiDraw: the device was not created with the feature binding_arrays", s.dev_result.error_text[0..s.dev_result.error_len]);
    } else {
        try t.expectEqual(@as(usize, 0), s.dev_result.errors);
    }
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}

test "require passes a feature the device was created with, silently" {
    fake.reset(.{ .devices = &.{discreteDevice("gpu")} });
    var s: Stack = undefined;
    try s.init(null);
    defer {
        object.release(s.device);
        object.release(s.adapter);
        s.inst.releasePublic();
    }
    s.device.features.insert(.multi_draw_indirect); // the fake device was not made with it, so the device is given it
    try t.expect(ext.require(s.device, .multi_draw_indirect, "wgzRenderPassMultiDraw"));
    try t.expectEqual(@as(usize, 0), s.dev_result.errors);
}
