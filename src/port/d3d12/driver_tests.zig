//! Instance, adapter, device and queue on the D3D12 backend against `fake_d3d12.zig`, plus the tests that need the system's D3D12
//! (which skip off Windows): bring-up reasons, adapter enumeration and selection with WARP, the floor, device creation, empty
//! submissions on the fence, the waits, loss, the debug layer's messages, and teardown in every order with nothing left alive.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const d3d = @import("../d3d12.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const adapter_mod = @import("../adapter.zig");
const device_mod = @import("../device.zig");
const dt = @import("../vulkan/driver_tests.zig");
const fake = @import("fake_d3d12.zig");
const d3d_device = @import("device.zig");

const t = std.testing;
const dc = d3d.c;
const Instance = instance_mod.Instance;
const Adapter = adapter_mod.Adapter;
const Device = device_mod.Device;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;
const eq = dt.eq;

/// A discrete GPU, an integrated one and WARP.
const discrete: fake.Adapter = .{ .name = "Arc", .device_id = 0x56a0 };
const integrated: fake.Adapter = .{ .name = "Iris", .device_id = 0x9a49, .uma = true, .dedicated_memory = 128 << 20 };

fn newInstance(validation: @import("../hal.zig").Validation) !*Instance {
    return Instance.create(std.heap.page_allocator, true, fake.source(), validation);
}

/// The adapter `options` selects on a fresh instance (whose reference the caller drops), or the failed result.
fn request(inst: *Instance, options: c.WGPURequestAdapterOptions) dt.AdapterResult {
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&options, ar.info(spontaneous));
    return ar;
}

/// An instance on the fake, an adapter chosen by `options` and a device on it, each with one reference.
const Stack = struct {
    inst: *Instance,
    adapter: *Adapter,
    device: *Device,
    dev_result: dt.DeviceResult = .{},

    fn init(self: *Stack, options: c.WGPURequestAdapterOptions, lost_mode: ?c.WGPUCallbackMode) !void {
        self.dev_result = .{};
        self.inst = try newInstance(.{});
        errdefer self.inst.releasePublic();
        const ar = request(self.inst, options);
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        self.adapter = ar.adapterPtr();
        errdefer object.release(self.adapter);
        const desc = self.dev_result.descriptor(lost_mode);
        _ = self.adapter.requestDevice(&desc, self.dev_result.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Success, self.dev_result.status);
        self.device = self.dev_result.devicePtr();
    }

    fn deinit(self: *Stack) void {
        self.device.releasePublic();
        object.release(self.adapter);
        self.inst.releasePublic();
    }

    fn dev(self: *const Stack) c.WGPUDevice {
        return object.handleOf(c.WGPUDevice, self.device);
    }

    /// Submits an empty command buffer.
    fn submitEmpty(self: *Stack) void {
        const queue = port.wgpuDeviceGetQueue(self.dev());
        defer port.wgpuQueueRelease(queue);
        const enc = port.wgpuDeviceCreateCommandEncoder(self.dev(), null);
        defer port.wgpuCommandEncoderRelease(enc);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
    }

    fn lostText(self: *const Stack) []const u8 {
        return self.dev_result.lost_text[0..self.dev_result.lost_len];
    }
};

const d3d12_only: c.WGPURequestAdapterOptions = .{ .backendType = c.WGPUBackendType_D3D12 };

// ---------------------------------------------------------------- instance and adapters

test "a D3D12 bring-up without DXGI 1.6, or whose factory fails, answers every request with the reason" {
    for ([_]d3d.HRESULT{ d3d.E_NOINTERFACE, d3d.E_FAIL }, [_][]const u8{ "DXGI 1.6 (Windows 10 1803) is needed", "CreateDXGIFactory2 failed: Unknown" }) |r, want| {
        fake.reset(.{ .adapters = &.{discrete}, .factory_result = r });
        const inst = try newInstance(.{});
        const ar = request(inst, d3d12_only);
        try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
        try t.expectEqualStrings(want, ar.message());
        inst.releasePublic();
        try fake.expectNothingLive();
    }
}

test "the system's D3D12 is Unavailable off Windows, saying so" {
    if (comptime d3d.is_windows) return error.SkipZigTest; // the system tests below cover Windows
    const inst = try Instance.create(std.heap.page_allocator, true, .{ .d3d12 = .system }, .{});
    defer inst.releasePublic();
    const ar = request(inst, d3d12_only);
    try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
    try t.expectEqualStrings("D3D12 needs Windows", ar.message());
}

test "requestAdapter(.d3d12) takes the discrete GPU, honours low power, and force_fallback gives WARP" {
    fake.reset(.{ .adapters = &.{ integrated, discrete } });
    const inst = try newInstance(.{});
    var picks: [3]*Adapter = undefined;
    for ([_]c.WGPURequestAdapterOptions{
        d3d12_only,
        .{ .backendType = c.WGPUBackendType_D3D12, .powerPreference = c.WGPUPowerPreference_LowPower },
        .{ .forceFallbackAdapter = 1 },
    }, &picks) |o, *p| {
        const ar = request(inst, o);
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        p.* = ar.adapterPtr();
    }
    try t.expectEqualStrings("Arc", picks[0].hal.d3d12.desc.name());
    try t.expectEqualStrings("Iris", picks[1].hal.d3d12.desc.name());
    try t.expectEqualStrings("Microsoft Basic Render Driver", picks[2].hal.d3d12.desc.name());
    try t.expectEqual(@as(usize, 3), inst.adapters.len); // the software adapter of the list is WARP, listed once
    try t.expectEqual(@as(i32, 0), fake.seen.live_adapters); // each DXGI adapter is released once read
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);

    var info: c.WGPUAdapterInfo = .{};
    _ = port.wgpuAdapterGetInfo(object.handleOf(c.WGPUAdapter, picks[2]), &info);
    try eq(c.WGPUBackendType_D3D12, info.backendType);
    try eq(c.WGPUAdapterType_CPU, info.adapterType);
    try t.expectEqual(@as(u32, 0x1414), info.vendorID);
    try t.expectEqualStrings("10.0.25976.1", info.description.data[0..info.description.length]);
    port.wgpuAdapterInfoFreeMembers(info);
    try t.expectEqual(adapter_mod.DeviceType.integrated, picks[1].hal.candidate().device_type);
    try t.expectEqual(@as(f32, 1e9 / 12e6), picks[0].hal.timestampPeriod());

    for (picks) |p| object.release(p);
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "an adapter below feature level 11_0, shader model 6.0 or binding tier 2 is refused, never reported lower" {
    var warp = fake.warp;
    warp.shader_model = dc.D3D_SHADER_MODEL_5_1;
    fake.reset(.{ .adapters = &.{
        .{ .name = "old", .feature_level = dc.D3D_FEATURE_LEVEL_10_1 },
        .{ .name = "tier 1", .binding_tier = dc.D3D12_RESOURCE_BINDING_TIER_1 },
    }, .warp = warp });
    const inst = try newInstance(.{});
    var ar = request(inst, d3d12_only);
    try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
    try t.expectEqualStrings("no adapter with the features the port needs", ar.message());
    ar = request(inst, .{ .forceFallbackAdapter = 1 });
    try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
    try t.expect(!inst.adapters[0].d3d12.desc.device);
    try t.expectEqual(@as(dc.D3D_SHADER_MODEL, dc.D3D_SHADER_MODEL_5_1), inst.adapters[2].d3d12.desc.shader_model);
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "the shader model is asked from the newest down until the runtime answers, and the capabilities are read" {
    fake.reset(.{ .adapters = &.{.{ .name = "gpu", .shader_model = dc.D3D_SHADER_MODEL_6_6, .feature_level = dc.D3D_FEATURE_LEVEL_12_0, .heap_tier = dc.D3D12_RESOURCE_HEAP_TIER_1, .driver_version = 0 }}, .runtime_shader_model = dc.D3D_SHADER_MODEL_6_2 });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    const a = ar.adapterPtr();
    const d = &a.hal.d3d12.desc;
    try t.expectEqual(@as(dc.D3D_SHADER_MODEL, dc.D3D_SHADER_MODEL_6_2), d.shader_model);
    try t.expectEqual(@as(dc.D3D_FEATURE_LEVEL, dc.D3D_FEATURE_LEVEL_12_0), d.feature_level);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_BINDING_TIER, dc.D3D12_RESOURCE_BINDING_TIER_3), d.binding_tier);
    try t.expectEqual(@as(dc.D3D12_RESOURCE_HEAP_TIER, dc.D3D12_RESOURCE_HEAP_TIER_1), d.heap_tier);
    try t.expectEqual(@as(u64, 12_000_000), d.timestamp_frequency);
    try t.expectEqual(@as(u32, 40), d.va_bits_per_resource);
    try t.expectEqual(@as(u64, 8 << 30), d.shared_system_memory);
    try t.expectEqualStrings("", d.driver()); // the adapter gave no version
    try eq(dc.D3D_FEATURE_LEVEL_11_0, fake.seen.last_min_feature_level);
    object.release(a);
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "wave operations are read from D3D12_OPTIONS1 and make subgroups" {
    fake.reset(.{ .adapters = &.{ .{ .name = "waves" }, .{ .name = "no waves", .wave_ops = false } } });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    try t.expect(inst.adapters[0].d3d12.desc.wave_ops and inst.adapters[0].d3d12.features().contains(.subgroups));
    try t.expect(!inst.adapters[1].d3d12.desc.wave_ops and !inst.adapters[1].d3d12.features().contains(.subgroups));
    object.release(ar.adapterPtr());
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "native 16-bit shader operations are read from D3D12_OPTIONS4 and, with shader model 6.2, make shader-f16" {
    fake.reset(.{ .adapters = &.{ .{ .name = "f16", .shader_model = dc.D3D_SHADER_MODEL_6_2 }, .{ .name = "no f16", .native_16bit = false } } });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    try t.expect(inst.adapters[0].d3d12.desc.native_16bit and inst.adapters[0].d3d12.features().contains(.shader_f16));
    try t.expect(!inst.adapters[1].d3d12.desc.native_16bit and !inst.adapters[1].d3d12.features().contains(.shader_f16));
    object.release(ar.adapterPtr());
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "a queue without timestamps reports a period of 0" {
    fake.reset(.{ .adapters = &.{.{ .name = "gpu", .timestamp_frequency = 0 }} });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    try t.expectEqual(@as(f32, 0), ar.adapterPtr().hal.timestampPeriod());
    object.release(ar.adapterPtr());
    inst.releasePublic();
}

test "an enumeration that fails ends the request with Error, naming D3D12" {
    fake.reset(.{ .adapters = &.{discrete}, .enum_result = d3d.E_FAIL });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    try eq(c.WGPURequestAdapterStatus_Error, ar.status);
    try t.expectEqualStrings("cannot enumerate the D3D12 adapters: Unknown", ar.message());
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "a D3D12 enumeration that fails leaves Vulkan's adapters: a Vulkan or default request gets one, a D3D12 one, or one no Vulkan adapter fits, says why not" {
    if (comptime !@import("../hal.zig").has_vulkan) return error.SkipZigTest;
    var source = @import("../vulkan/fake_vk.zig").startEveryFeature();
    fake.reset(.{ .adapters = &.{discrete}, .enum_result = d3d.E_FAIL });
    source.d3d12 = fake.source().d3d12;
    const inst = try Instance.create(std.heap.page_allocator, true, source, .{});
    for ([_]c.WGPURequestAdapterOptions{ .{ .backendType = c.WGPUBackendType_Vulkan }, .{} }) |o| {
        const ar = request(inst, o);
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        try t.expect(ar.adapterPtr().hal == .vulkan);
        object.release(ar.adapterPtr());
    }
    const dx = request(inst, d3d12_only);
    try eq(c.WGPURequestAdapterStatus_Error, dx.status);
    try t.expectEqualStrings("cannot enumerate the D3D12 adapters: Unknown", dx.message());
    // A request of any backend that no Vulkan adapter fits (the fake GPU is no fallback) says D3D12 might have had one.
    const fallback = request(inst, .{ .forceFallbackAdapter = 1 });
    try eq(c.WGPURequestAdapterStatus_Error, fallback.status);
    try t.expectEqualStrings("cannot enumerate the D3D12 adapters: Unknown", fallback.message());
    inst.releasePublic();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- devices

test "requestDevice makes a device at feature level 11_0 on the adapter found again by its LUID, or on WARP" {
    for ([_]c.WGPURequestAdapterOptions{ d3d12_only, .{ .forceFallbackAdapter = 1 } }, [_]bool{ false, true }) |o, is_warp| {
        fake.reset(.{ .adapters = &.{ integrated, discrete } });
        var s: Stack = undefined;
        try s.init(o, null);
        try eq(dc.D3D_FEATURE_LEVEL_11_0, fake.seen.last_min_feature_level);
        try t.expectEqual(@as(u32, @intFromBool(!is_warp)), fake.seen.luid_lookups);
        try t.expectEqual(@as(u32, 1) + @intFromBool(is_warp), fake.seen.warp_lookups); // enumeration asks once
        try t.expectEqual(@as(i32, 1), fake.seen.live_devices);
        try t.expectEqual(@as(i32, 1), fake.seen.live_queues);
        try t.expectEqual(@as(i32, 2), fake.seen.live_fences);
        try t.expectEqual(@as(i32, 0), fake.seen.live_adapters);
        const want: []const u8 = if (is_warp) "Microsoft Basic Render Driver" else "Arc";
        try t.expectEqualStrings(want, s.adapter.hal.d3d12.desc.name());
        s.deinit();
        try fake.expectNothingLive();
    }
}

test "a device that cannot be made, or whose queue, fences or zeroed buffer cannot, ends the request with Error and leaves nothing behind" {
    for ([_]fake.Config{
        .{ .adapters = &.{discrete}, .fail_device_from = 2 }, // after enumeration's two
        .{ .adapters = &.{discrete}, .create_queue_result = d3d.E_OUTOFMEMORY },
        .{ .adapters = &.{discrete}, .fail_method = "CreateFence" },
        .{ .adapters = &.{discrete}, .fail_method = "CreateFence", .fail_after = 1 },
        .{ .adapters = &.{discrete}, .fail_method = "Map" }, // the zeroed upload buffer
        .{ .adapters = &.{discrete}, .fail_method = "CreateCommandSignature" }, // the indirect signatures, made last
        .{ .adapters = &.{discrete}, .fail_method = "CreateCommandSignature", .fail_after = 2 },
    }) |cfg| {
        fake.reset(cfg);
        const inst = try newInstance(.{});
        const ar = request(inst, d3d12_only);
        var dr: dt.DeviceResult = .{};
        _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Error, dr.status);
        try t.expectEqualStrings("cannot create the device: OutOfDeviceMemory", dr.message());
        object.release(ar.adapterPtr());
        inst.releasePublic();
        try fake.expectNothingLive();
    }
}

test "expectNothingLive fails, naming the count, while an object the fake made is alive" {
    fake.reset(.{});
    var raw: ?*anyopaque = null;
    try eq(d3d.S_OK, fake.entryPoints().createFactory(0, &d3d.iid.IDXGIFactory6, &raw));
    try t.expectError(error.TestExpectedEqual, fake.expectNothingLive());
    d3d.release(@as(*dc.IDXGIFactory6, @ptrCast(@alignCast(raw.?))));
    try fake.expectNothingLive();
}

test "an adapter gone by the time its device is made (EnumAdapterByLuid finds none) ends the request with Error" {
    fake.reset(.{ .adapters = &.{discrete} });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    fake.config.adapters = &.{};
    var dr: dt.DeviceResult = .{};
    _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
    try eq(c.WGPURequestDeviceStatus_Error, dr.status);
    try t.expectEqual(@as(u32, 1), fake.seen.luid_lookups);
    object.release(ar.adapterPtr());
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "empty submissions signal their serials, complete, and reuse the command list once it retired" {
    fake.reset(.{ .adapters = &.{discrete} });
    var s: Stack = undefined;
    try s.init(d3d12_only, null);
    s.submitEmpty();
    s.submitEmpty(); // the first retired as this one began: its list is reset for it
    try t.expectEqual(@as(u32, 2), fake.seen.executes);
    try t.expectEqual(@as(u64, 2), fake.seen.last_signal);
    try t.expectEqual(@as(i32, 1), fake.seen.live_lists);
    try t.expectEqual(@as(u32, 1), fake.seen.allocator_resets);
    try t.expectEqual(@as(u32, 1), fake.seen.list_resets);
    try t.expect(s.device.poll(true));
    try t.expectEqual(@as(u64, 2), s.device.completed);
    s.deinit();
    try fake.expectNothingLive();
}

test "a submission whose command list cannot be made loses the device and leaves nothing behind" {
    for ([_][]const u8{ "CreateCommandAllocator", "CreateCommandList" }) |method| {
        fake.reset(.{ .adapters = &.{discrete}, .fail_method = method });
        var s: Stack = undefined;
        try s.init(d3d12_only, spontaneous);
        s.submitEmpty();
        try t.expect(s.device.isLost());
        try t.expect(std.mem.endsWith(u8, s.lostText(), "failed with OutOfDeviceMemory"));
        try t.expectEqual(@as(u32, 0), fake.seen.executes);
        s.deinit();
        try fake.expectNothingLive();
    }
}

test "poll(true) waits on the fence with the hang timeout, and a submission past it loses the device once" {
    fake.reset(.{ .adapters = &.{discrete}, .auto_complete = false });
    var s: Stack = undefined;
    try s.init(d3d12_only, process);
    s.submitEmpty();
    s.device.hang_timeout_ms = 5;
    try t.expect(s.device.poll(true)); // lost: nothing left that can finish
    try t.expectEqual(@as(u32, 5), fake.seen.last_wait_ms);
    try t.expectEqual(@as(u64, 1), fake.seen.last_wait_value);
    try t.expect(s.device.isLost());
    s.inst.processEvents();
    try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
    try t.expectEqualStrings("the device hung: submission 1 did not complete within 5 ms", s.lostText());
    s.deinit(); // the queue drains before the device goes, and the wait's event outlives the fence
    try fake.expectNothingLive();
}

test "a fence wait whose event cannot be set loses the device, naming the call, and closes the event" {
    fake.reset(.{ .adapters = &.{discrete}, .auto_complete = false, .fail_method = "SetEventOnCompletion" });
    var s: Stack = undefined;
    try s.init(d3d12_only, process);
    s.submitEmpty();
    try t.expect(s.device.poll(true));
    try t.expect(s.device.isLost());
    s.inst.processEvents();
    try t.expect(std.mem.indexOf(u8, s.lostText(), "SetEventOnCompletion") != null);
    fake.config.fail_method = null;
    s.deinit();
    try fake.expectNothingLive();
}

test "a submission that completes while poll waits is retired" {
    const S = struct {
        fn finish() void {
            fake.setCompleted(1);
        }
    };
    fake.reset(.{ .adapters = &.{discrete}, .auto_complete = false, .on_wait = S.finish });
    var s: Stack = undefined;
    try s.init(d3d12_only, null);
    s.submitEmpty();
    try t.expect(!s.device.poll(false));
    try t.expect(s.device.poll(true));
    try t.expectEqual(@as(u64, 1), s.device.completed);
    fake.setCompleted(0); // a fence never goes backwards for the port
    _ = s.device.poll(false);
    try t.expectEqual(@as(u64, 1), s.device.completed);
    s.deinit();
    try fake.expectNothingLive();
}

test "a removed device is lost from poll, naming GetCompletedValue, or from a wait, naming SetEventOnCompletion" {
    const S = struct {
        fn removeNow() void {
            fake.remove(d3d.DXGI_ERROR_DEVICE_HUNG);
        }
    };
    for ([_]bool{ false, true }) |while_waiting| {
        fake.reset(.{ .adapters = &.{discrete}, .auto_complete = false, .on_wait = if (while_waiting) S.removeNow else null });
        var s: Stack = undefined;
        try s.init(d3d12_only, spontaneous);
        s.submitEmpty();
        if (!while_waiting) fake.remove(d3d.DXGI_ERROR_DEVICE_REMOVED);
        _ = s.device.poll(while_waiting);
        try t.expect(s.device.isLost());
        try t.expectEqual(@as(usize, 1), s.dev_result.lost_calls);
        const call: @import("../hal.zig").Call = if (while_waiting) .wait else .completed;
        const reason = if (while_waiting) "DXGI_ERROR_DEVICE_HUNG" else "DXGI_ERROR_DEVICE_REMOVED";
        var want: [160]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&want, "the device was lost: {s} failed with DeviceLost; GetDeviceRemovedReason: {s}", .{ s.device.hal.callName(call), reason }), s.lostText());
        s.deinit();
        try fake.expectNothingLive();
    }
}

test "a wait that cannot make its event loses the device" {
    fake.reset(.{ .adapters = &.{discrete}, .auto_complete = false, .event_fails = true });
    var s: Stack = undefined;
    try s.init(d3d12_only, spontaneous);
    s.submitEmpty();
    _ = s.device.poll(true);
    try t.expect(s.device.isLost());
    try t.expect(std.mem.endsWith(u8, s.lostText(), "failed with OutOfHostMemory"));
    fake.config.event_fails = false;
    s.deinit();
    try fake.expectNothingLive();
}

test "releasing the instance, adapter, device and queue in any order frees everything" {
    for (0..24) |code| {
        fake.reset(.{ .adapters = &.{discrete} });
        var s: Stack = undefined;
        try s.init(d3d12_only, null);
        s.submitEmpty();
        const queue = port.wgpuDeviceGetQueue(s.dev());
        var remaining = [_]u8{ 0, 1, 2, 3 };
        var left: usize = 4;
        var rest = code;
        while (left > 0) : (left -= 1) {
            const pick = rest % left;
            rest /= left;
            switch (remaining[pick]) {
                0 => s.inst.releasePublic(),
                1 => object.release(s.adapter),
                2 => s.device.releasePublic(),
                else => port.wgpuQueueRelease(queue),
            }
            remaining[pick] = remaining[left - 1];
        }
        try fake.expectNothingLive();
    }
}

// ---------------------------------------------------------------- the debug layer

/// What the message sink received.
const Sunk = struct {
    var count: usize = 0;
    var levels: [4]std.log.Level = undefined;
    var texts: [4][32]u8 = undefined;
    var lens: [4]usize = undefined;

    fn sink(level: std.log.Level, msg: []const u8) void {
        levels[count] = level;
        lens[count] = @min(msg.len, 32);
        @memcpy(texts[count][0..lens[count]], msg[0..lens[count]]);
        count += 1;
    }

    fn text(i: usize) []const u8 {
        return texts[i][0..lens[i]];
    }
};

test "the debug layer goes on before any device, and its messages reach the sink at their severity after a submission" {
    fake.reset(.{ .adapters = &.{discrete}, .debug_layer = true });
    const saved = d3d_device.message_sink;
    defer d3d_device.message_sink = saved;
    d3d_device.message_sink = Sunk.sink;
    Sunk.count = 0;
    const inst = try newInstance(.{ .d3d12 = true });
    try t.expect(fake.seen.debug_enabled);
    const ar = request(inst, d3d12_only);
    var dr: dt.DeviceResult = .{};
    _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
    try t.expectEqual(@as(i32, 1), fake.seen.live_info_queues);
    fake.addMessage(dc.D3D12_MESSAGE_SEVERITY_WARNING, "careful");
    fake.addMessage(dc.D3D12_MESSAGE_SEVERITY_INFO, "fyi");
    var s: Stack = .{ .inst = inst, .adapter = ar.adapterPtr(), .device = dr.devicePtr() };
    s.submitEmpty();
    try t.expectEqual(@as(usize, 2), Sunk.count);
    try t.expectEqual(std.log.Level.warn, Sunk.levels[0]);
    try t.expectEqualStrings("careful", Sunk.text(0));
    try t.expectEqual(std.log.Level.info, Sunk.levels[1]);
    try t.expectEqualStrings("fyi", Sunk.text(1));
    fake.addMessage(dc.D3D12_MESSAGE_SEVERITY_MESSAGE, "at close");
    s.deinit();
    try t.expectEqual(@as(usize, 3), Sunk.count);
    try fake.expectNothingLive();
}

test "with the debug layer, DXGI's too where installed: a debug factory whose messages reach the sink; else a plain factory" {
    const saved = d3d_device.message_sink;
    defer d3d_device.message_sink = saved;
    d3d_device.message_sink = Sunk.sink;
    for ([_]bool{ true, false }) |dxgi| {
        fake.reset(.{ .adapters = &.{discrete}, .debug_layer = true, .dxgi_debug_layer = dxgi });
        Sunk.count = 0;
        const inst = try newInstance(.{ .d3d12 = true });
        try t.expectEqual(@as(dc.UINT, if (dxgi) dc.DXGI_CREATE_FACTORY_DEBUG else 0), fake.seen.factory_flags);
        try t.expectEqual(@as(i32, @intFromBool(dxgi)), fake.seen.live_dxgi_info_queues);
        const ar = request(inst, d3d12_only);
        var dr: dt.DeviceResult = .{};
        _ = ar.adapterPtr().requestDevice(null, dr.info(spontaneous));
        var s: Stack = .{ .inst = inst, .adapter = ar.adapterPtr(), .device = dr.devicePtr() };
        fake.addDxgiMessage(dc.D3D12_MESSAGE_SEVERITY_WARNING, "dxgi: careful");
        s.submitEmpty();
        try t.expectEqual(@as(usize, @intFromBool(dxgi)), Sunk.count);
        if (dxgi) {
            try t.expectEqual(std.log.Level.warn, Sunk.levels[0]);
            try t.expectEqualStrings("dxgi: careful", Sunk.text(0));
        }
        s.deinit();
        try fake.expectNothingLive();
    }
}

test "a debug layer asked for and not installed leaves D3D12 unavailable, saying so, so no run thinks it validated" {
    fake.reset(.{ .adapters = &.{discrete} });
    const inst = try newInstance(.{ .d3d12 = true });
    try t.expect(!fake.seen.debug_enabled);
    const ar = request(inst, d3d12_only);
    try eq(c.WGPURequestAdapterStatus_Unavailable, ar.status);
    try t.expectEqualStrings("the D3D12 debug layer was asked for (WGZ_D3D12_DEBUG=1) and is not installed (the Graphics Tools optional feature)", ar.message());
    inst.releasePublic();
    try fake.expectNothingLive();
}

test "without the debug layer asked for, a device has none" {
    fake.reset(.{ .adapters = &.{discrete}, .debug_layer = true });
    var s: Stack = undefined;
    try s.init(d3d12_only, null);
    try t.expect(!fake.seen.debug_enabled);
    try t.expectEqual(@as(i32, 0), fake.seen.live_info_queues);
    s.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- labels and host visibility

test "the backend records labels and host visibility itself" {
    fake.reset(.{ .adapters = &.{discrete} });
    var s: Stack = undefined;
    try s.init(d3d12_only, null);
    const d = &s.device.hal.d3d12;

    const cmd = try d.beginCommands();
    d.beginLabel(cmd, "pass");
    d.hostVisible(cmd);
    d.endLabel(cmd);
    try t.expectEqual(@as(u32, 1), fake.seen.labels_begun);
    try t.expectEqual(@as(u32, 1), fake.seen.labels_ended);
    try t.expectEqual(@as(u32, 1), fake.seen.last_label_metadata); // an ANSI string
    try t.expectEqual(@as(u32, 5), fake.seen.last_label_size);
    try t.expectEqualStrings("pass", std.mem.sliceTo(&fake.seen.last_label, 0));
    d.recycleCommands(cmd); // never submitted: closed, so the next use can reset it
    const again = try d.beginCommands();
    try t.expect(again == cmd);
    d.recycleCommands(again);
    try t.expectEqual(d3d_device.Device.callName(d, .create_swapchain), "IDXGIFactory2::CreateSwapChainForHwnd");
    for ([_]@import("../hal.zig").Call{ .wait_queue, .acquire, .present }) |call| try t.expect(d.callName(call).len != 0);
    s.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- the system's D3D12

test "the system's D3D12 gives a device on the GPU and on WARP, which submit and poll (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    const inst = try instance_mod.createSystem();
    defer inst.releasePublic();
    for ([_]c.WGPURequestAdapterOptions{ d3d12_only, .{ .backendType = c.WGPUBackendType_D3D12, .forceFallbackAdapter = 1 } }, [_]bool{ false, true }) |o, is_warp| {
        const ar = request(inst, o);
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        const a = ar.adapterPtr();
        defer object.release(a);
        try eq(c.WGPUBackendType_D3D12, a.hal.identity().backend);
        try t.expectEqual(is_warp, a.hal.candidate().device_type == .cpu);
        var dr: dt.DeviceResult = .{};
        const desc = dr.descriptor(spontaneous);
        _ = a.requestDevice(&desc, dr.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Success, dr.status);
        var s: Stack = .{ .inst = inst, .adapter = a, .device = dr.devicePtr(), .dev_result = dr };
        defer s.device.releasePublic();
        s.submitEmpty();
        s.submitEmpty();
        try t.expect(s.device.poll(true));
        try t.expectEqual(@as(u64, 2), s.device.completed);
        try t.expect(a.limits.maxTextureDimension2D >= 16384);
        try t.expect(a.hal.timestampPeriod() > 0);
        if (std.c.getenv("WGZ_D3D12_REPORT") != null) report(&a.hal.d3d12, &s.device.hal.d3d12);
    }
}

/// Prints what an adapter and a device on it report, for `docs/design/d3d12-backend.md` ("Measured").
fn report(a: *const @import("adapter.zig").Adapter, d: *const d3d_device.Device) void {
    const p = std.debug.print;
    const desc = &a.desc;
    p("{s}: vendor 0x{x} device 0x{x}, driver {s}, {d} MiB dedicated, FL 0x{x}, SM 0x{x}, binding tier {d}, heap tier {d}, UMA {}, timestamps {d} Hz\n", .{
        desc.name(), desc.vendor_id, desc.device_id, desc.driver(), desc.dedicated_video_memory >> 20, desc.feature_level, desc.shader_model, desc.binding_tier, desc.heap_tier, desc.uma, desc.timestamp_frequency,
    });
    var o: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS = .{};
    _ = d3d.invoke(d.device, "CheckFeatureSupport", .{ dc.D3D12_FEATURE_D3D12_OPTIONS, @as(?*anyopaque, @ptrCast(&o)), @as(dc.UINT, @sizeOf(@TypeOf(o))) });
    var o1: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS1 = .{};
    _ = d3d.invoke(d.device, "CheckFeatureSupport", .{ dc.D3D12_FEATURE_D3D12_OPTIONS1, @as(?*anyopaque, @ptrCast(&o1)), @as(dc.UINT, @sizeOf(@TypeOf(o1))) });
    p("  typed UAV load of additional formats {}, ROVs {}, wave ops {} (lanes {d}-{d}), int64 {}\n", .{ o.TypedUAVLoadAdditionalFormats != 0, o.ROVsSupported != 0, o1.WaveOps != 0, o1.WaveLaneCountMin, o1.WaveLaneCountMax, o1.Int64ShaderOps != 0 });
    var o9: dc.D3D12_FEATURE_DATA_D3D12_OPTIONS9 = .{};
    _ = d3d.invoke(d.device, "CheckFeatureSupport", .{ dc.D3D12_FEATURE_D3D12_OPTIONS9, @as(?*anyopaque, @ptrCast(&o9)), @as(dc.UINT, @sizeOf(@TypeOf(o9))) });
    p("  64-bit atomics on group-shared memory {}, on typed resources {}\n", .{ o9.AtomicInt64OnGroupSharedSupported != 0, o9.AtomicInt64OnTypedResourceSupported != 0 });
    const formats = [_]struct { []const u8, dc.DXGI_FORMAT }{
        .{ "R8G8B8A8_UNORM", dc.DXGI_FORMAT_R8G8B8A8_UNORM },         .{ "B8G8R8A8_UNORM", dc.DXGI_FORMAT_B8G8R8A8_UNORM },
        .{ "R16G16B16A16_FLOAT", dc.DXGI_FORMAT_R16G16B16A16_FLOAT }, .{ "R32G32B32A32_FLOAT", dc.DXGI_FORMAT_R32G32B32A32_FLOAT },
        .{ "R32_FLOAT", dc.DXGI_FORMAT_R32_FLOAT },                   .{ "R11G11B10_FLOAT", dc.DXGI_FORMAT_R11G11B10_FLOAT },
        .{ "R10G10B10A2_UNORM", dc.DXGI_FORMAT_R10G10B10A2_UNORM },   .{ "D24_UNORM_S8_UINT", dc.DXGI_FORMAT_D24_UNORM_S8_UINT },
        .{ "D32_FLOAT", dc.DXGI_FORMAT_D32_FLOAT },                   .{ "D32_FLOAT_S8X24_UINT", dc.DXGI_FORMAT_D32_FLOAT_S8X24_UINT },
    };
    for (formats) |f| {
        var fs: dc.D3D12_FEATURE_DATA_FORMAT_SUPPORT = .{ .Format = f[1] };
        _ = d3d.invoke(d.device, "CheckFeatureSupport", .{ dc.D3D12_FEATURE_FORMAT_SUPPORT, @as(?*anyopaque, @ptrCast(&fs)), @as(dc.UINT, @sizeOf(@TypeOf(fs))) });
        p("  {s}: support1 0x{x:0>8} support2 0x{x:0>8}\n", .{ f[0], fs.Support1, fs.Support2 });
    }
}

test "64-bit integer operations are read from D3D12_OPTIONS1 and the 64-bit atomics from D3D12_OPTIONS9 and the shader model" {
    fake.reset(.{ .adapters = &.{
        .{ .name = "wide" },
        .{ .name = "no int64", .int64_ops = false },
        .{ .name = "no shared atomics", .atomic_int64_group_shared = false },
        .{ .name = "sm 6.5", .shader_model = dc.D3D_SHADER_MODEL_6_5 },
    } });
    const inst = try newInstance(.{});
    const ar = request(inst, d3d12_only);
    try t.expect(inst.adapters[0].d3d12.features().contains(.shader_int64) and inst.adapters[0].d3d12.features().contains(.shader_int64_atomics));
    try t.expect(!inst.adapters[1].d3d12.features().contains(.shader_int64) and !inst.adapters[1].d3d12.features().contains(.shader_int64_atomics));
    try t.expect(inst.adapters[2].d3d12.features().contains(.shader_int64) and !inst.adapters[2].d3d12.features().contains(.shader_int64_atomics));
    try t.expect(inst.adapters[3].d3d12.features().contains(.shader_int64) and !inst.adapters[3].d3d12.features().contains(.shader_int64_atomics));
    object.release(ar.adapterPtr());
    inst.releasePublic();
    try fake.expectNothingLive();
}
