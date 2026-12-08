//! Buffers, `writeBuffer`, copies, submission, mapping and retire, through the exported `wgpu*` functions against `fake_vk.zig`:
//! one test per validation rule, the map state machine (including `Aborted` inside `unmap` and release), the buffer barrier
//! rules end to end, memory-type choice, and failure sweeps over every Vulkan call and every host allocation.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const buffer_mod = @import("../buffer.zig");
const hal = @import("../hal.zig");
const vk_buffer = @import("buffer.zig");
const device_mod = @import("../device.zig");
const instance_mod = @import("../instance.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Buffer = buffer_mod.Buffer;

const map_read = c.WGPUBufferUsage_MapRead;
const map_write = c.WGPUBufferUsage_MapWrite;
const copy_src = c.WGPUBufferUsage_CopySrc;
const copy_dst = c.WGPUBufferUsage_CopyDst;
const process = c.WGPUCallbackMode_AllowProcessEvents;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;

/// Records map callbacks.
pub const MapRecord = struct {
    calls: u32 = 0,
    status: c.WGPUMapAsyncStatus = 0,
    text: [256]u8 = undefined,
    len: usize = 0,
    /// Called from inside the callback, to see what the port holds there.
    probe: ?*const fn () void = null,

    pub fn onMap(status: c.WGPUMapAsyncStatus, msg: c.WGPUStringView, ud1: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {
        const self: *MapRecord = @ptrCast(@alignCast(ud1.?));
        self.calls += 1;
        self.status = status;
        self.len = msg.length;
        @memcpy(self.text[0..msg.length], msg.data[0..msg.length]);
        if (self.probe) |p| p();
    }

    pub fn info(self: *MapRecord, mode: c.WGPUCallbackMode) c.WGPUBufferMapCallbackInfo {
        return .{ .mode = mode, .callback = onMap, .userdata1 = self };
    }

    pub fn message(self: *const MapRecord) []const u8 {
        return self.text[0..self.len];
    }
};

/// A device on the fake driver, with its queue, driven through the exports.
pub const Rig = struct {
    inst: *instance_mod.Instance,
    adapter: c.WGPUAdapter,
    device: *device_mod.Device,
    dev_result: dt.DeviceResult,
    dev: c.WGPUDevice,
    queue: c.WGPUQueue,

    pub fn init(self: *Rig, cfg: fake.Config) !void {
        try self.initOn(cfg, std.heap.page_allocator, true);
    }

    /// As `init`, with `parent` as the instance's allocator (`leak_check`: the instance wraps it in the leak-checking allocator).
    pub fn initOn(self: *Rig, cfg: fake.Config, parent: std.mem.Allocator, leak_check: bool) !void {
        try self.initWith(cfg, parent, leak_check, &.{});
    }

    /// As `initOn`, with the device requested with `features`.
    pub fn initWith(self: *Rig, cfg: fake.Config, parent: std.mem.Allocator, leak_check: bool, features: []const c.WGPUFeatureName) !void {
        try self.initChained(cfg, parent, leak_check, features, null);
    }

    /// As `initWith`, with `chain` as the device descriptor's `nextInChain`.
    pub fn initChained(self: *Rig, cfg: fake.Config, parent: std.mem.Allocator, leak_check: bool, features: []const c.WGPUFeatureName, chain: ?*const c.WGPUChainedStruct) !void {
        var config = cfg;
        if (config.devices.len == 0) config.devices = &.{dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)};
        fake.reset(config);
        self.dev_result = .{};
        self.inst = try instance_mod.Instance.create(parent, leak_check, fake.source(), .{});
        errdefer self.inst.releasePublic();
        var ar: dt.AdapterResult = .{};
        _ = port.wgpuInstanceRequestAdapter(object.handleOf(c.WGPUInstance, self.inst), null, ar.info(process));
        self.pump();
        try dt.eq(c.WGPURequestAdapterStatus_Success, ar.status);
        self.adapter = ar.adapter;
        errdefer port.wgpuAdapterRelease(self.adapter);
        var desc = self.dev_result.descriptor(process);
        desc.requiredFeatureCount = features.len;
        desc.requiredFeatures = features.ptr;
        desc.nextInChain = @constCast(chain);
        _ = port.wgpuAdapterRequestDevice(self.adapter, &desc, self.dev_result.info(process));
        self.pump();
        try dt.eq(c.WGPURequestDeviceStatus_Success, self.dev_result.status);
        self.device = self.dev_result.devicePtr();
        self.dev = self.dev_result.device;
        self.queue = port.wgpuDeviceGetQueue(self.dev);
    }

    /// Releases everything and checks the fake driver holds nothing.
    pub fn deinit(self: *Rig) !void {
        port.wgpuQueueRelease(self.queue);
        port.wgpuDeviceRelease(self.dev);
        port.wgpuAdapterRelease(self.adapter);
        port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, self.inst));
        try expectNothingLive();
    }

    pub fn errorCount(self: *const Rig) usize {
        return self.dev_result.errors;
    }

    pub fn lastError(self: *const Rig) []const u8 {
        return self.dev_result.error_text[0..self.dev_result.error_len];
    }

    pub fn buffer(self: *Rig, usage: u64, size: u64) c.WGPUBuffer {
        const d: c.WGPUBufferDescriptor = .{ .usage = usage, .size = size };
        return port.wgpuDeviceCreateBuffer(self.dev, &d);
    }

    pub fn mappedBuffer(self: *Rig, usage: u64, size: u64) c.WGPUBuffer {
        const d: c.WGPUBufferDescriptor = .{ .usage = usage, .size = size, .mappedAtCreation = 1 };
        return port.wgpuDeviceCreateBuffer(self.dev, &d);
    }

    pub fn write(self: *Rig, buf: c.WGPUBuffer, offset: u64, data: []const u8) void {
        port.wgpuQueueWriteBuffer(self.queue, buf, offset, data.ptr, data.len);
    }

    pub fn encoder(self: *Rig) c.WGPUCommandEncoder {
        return port.wgpuDeviceCreateCommandEncoder(self.dev, null);
    }

    /// Records one copy, finishes and submits it.
    pub fn copy(self: *Rig, src: c.WGPUBuffer, src_offset: u64, dst: c.WGPUBuffer, dst_offset: u64, size: u64) void {
        const enc = self.encoder();
        port.wgpuCommandEncoderCopyBufferToBuffer(enc, src, src_offset, dst, dst_offset, size);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuCommandEncoderRelease(enc);
        port.wgpuQueueSubmit(self.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
    }

    pub fn map(self: *Rig, buf: c.WGPUBuffer, mode: u64, offset: usize, size: usize, rec: *MapRecord, cb_mode: c.WGPUCallbackMode) void {
        _ = self;
        _ = port.wgpuBufferMapAsync(buf, mode, offset, size, rec.info(cb_mode));
    }

    pub fn pump(self: *Rig) void {
        port.wgpuInstanceProcessEvents(object.handleOf(c.WGPUInstance, self.inst));
    }

    /// The bytes of a mapped buffer.
    pub fn bytes(buf: c.WGPUBuffer, offset: usize, len: usize) ?[]const u8 {
        const p = port.wgpuBufferGetConstMappedRange(buf, offset, len) orelse return null;
        return @as([*]const u8, @ptrCast(p))[0..len];
    }
};

pub fn expectNothingLive() !void {
    try t.expectEqual(@as(i32, 0), fake.seen.live_instances);
    try t.expectEqual(@as(i32, 0), fake.seen.live_devices);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try t.expectEqual(@as(i32, 0), fake.seen.live_views);
    try t.expectEqual(@as(i32, 0), fake.seen.live_memories);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pools);
    try t.expectEqual(@as(i32, 0), fake.seen.live_semaphores);
    try t.expectEqual(@as(i32, 0), fake.seen.live_fences);
    try t.expectEqual(@as(i32, 0), fake.seen.live_surfaces);
    try t.expectEqual(@as(i32, 0), fake.seen.live_swapchains);
    try t.expectEqual(@as(i32, 0), fake.seen.live_shaders);
    try t.expectEqual(@as(i32, 0), fake.seen.live_set_layouts);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipeline_layouts);
    try t.expectEqual(@as(i32, 0), fake.seen.live_descriptor_pools);
    try t.expectEqual(@as(i32, 0), fake.seen.live_sets);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipelines);
    try t.expectEqual(@as(i32, 0), fake.seen.live_samplers);
    try t.expectEqual(@as(i32, 0), fake.seen.live_query_pools);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipeline_caches);
    try t.expectEqual(@as(i32, 0), fake.seen.live_render_passes);
    try t.expectEqual(@as(i32, 0), fake.seen.live_framebuffers);
    if (gpu.log.violations != 0) std.debug.print("the fake driver counted {d} violations, the last at line {d} of a fake (vulkan/fake_vk.zig or fake/gpu.zig)\n", .{ gpu.log.violations, gpu.log.last_violation_line });
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
}

/// Memory like a discrete GPU's: device-local only, plain host memory, cached host memory.
pub fn discrete() fake.Device {
    var d = dt.fakeDevice("discrete", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.memory = std.mem.zeroes(vc.VkPhysicalDeviceMemoryProperties);
    const local = vc.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
    const host = vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    d.desc.memory.memoryTypeCount = 3;
    d.desc.memory.memoryTypes[0] = .{ .propertyFlags = local, .heapIndex = 0 };
    d.desc.memory.memoryTypes[1] = .{ .propertyFlags = host, .heapIndex = 1 };
    d.desc.memory.memoryTypes[2] = .{ .propertyFlags = host | vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT, .heapIndex = 1 };
    d.desc.memory.memoryHeapCount = 2;
    d.desc.memory.memoryHeaps[0] = .{ .size = 256 << 20, .flags = vc.VK_MEMORY_HEAP_DEVICE_LOCAL_BIT };
    d.desc.memory.memoryHeaps[1] = .{ .size = 1 << 30, .flags = 0 };
    return d;
}

/// Host-visible memory that is not coherent: device-local, host-cached and plain host types.
pub fn noncoherent() fake.Device {
    var d = discrete();
    d.desc.memory.memoryTypes[0].propertyFlags |= vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
    d.desc.memory.memoryTypes[2].propertyFlags = vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
    return d;
}

// ---------------------------------------------------------------- pure rules

test "memory type choice honours the required flags, then the preferred ones, then the lowest index" {
    const props = discrete().desc.memory;
    const local = vc.VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
    const visible = vc.VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
    const coherent = vc.VK_MEMORY_PROPERTY_HOST_COHERENT_BIT;
    const cached = vc.VK_MEMORY_PROPERTY_HOST_CACHED_BIT;
    try t.expectEqual(@as(?u32, 0), vk_buffer.chooseMemoryType(&props, 0xFF, 0, local));
    try t.expectEqual(@as(?u32, 2), vk_buffer.chooseMemoryType(&props, 0xFF, visible, cached));
    try t.expectEqual(@as(?u32, 1), vk_buffer.chooseMemoryType(&props, 0xFF, visible | coherent, 0));
    try t.expectEqual(@as(?u32, 1), vk_buffer.chooseMemoryType(&props, 0b010, visible, cached)); // the cached type is not allowed
    try t.expectEqual(@as(?u32, 1), vk_buffer.chooseMemoryType(&props, 0b110, visible, 0)); // lowest index on a tie
    try t.expectEqual(@as(?u32, null), vk_buffer.chooseMemoryType(&props, 0b001, visible, 0));
    try t.expectEqual(@as(?u32, 1), vk_buffer.chooseMemoryType(&props, 0b110, 0, local)); // preferences never exclude
    try t.expectEqual(@as(?u32, null), vk_buffer.chooseMemoryType(&props, 0, 0, 0));
    try t.expectEqual(@as(?u32, null), vk_buffer.chooseMemoryType(&props, 0xFF, vc.VK_MEMORY_PROPERTY_PROTECTED_BIT, 0));
}

test "usage maps to Vulkan usage, memory class and size" {
    try t.expectEqual(@as(vc.VkBufferUsageFlags, vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT), vk_buffer.vkUsage(map_read | copy_dst));
    const all = vk_buffer.vkUsage(copy_src | c.WGPUBufferUsage_Index | c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_Uniform | c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_Indirect);
    const expected = vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT | vc.VK_BUFFER_USAGE_TRANSFER_SRC_BIT | vc.VK_BUFFER_USAGE_INDEX_BUFFER_BIT |
        vc.VK_BUFFER_USAGE_VERTEX_BUFFER_BIT | vc.VK_BUFFER_USAGE_UNIFORM_BUFFER_BIT | vc.VK_BUFFER_USAGE_STORAGE_BUFFER_BIT | vc.VK_BUFFER_USAGE_INDIRECT_BUFFER_BIT;
    try t.expectEqual(@as(vc.VkBufferUsageFlags, expected), all);
    try t.expectEqual(hal.MemoryClass.readback, buffer_mod.classOf(map_read | copy_dst));
    try t.expectEqual(hal.MemoryClass.upload, buffer_mod.classOf(map_write | copy_src));
    try t.expectEqual(hal.MemoryClass.device_local, buffer_mod.classOf(c.WGPUBufferUsage_Storage));
    try t.expectEqual(@as(u64, 4), buffer_mod.paddedSize(0));
    try t.expectEqual(@as(u64, 8), buffer_mod.paddedSize(5));
    try t.expectEqual(@as(u64, 16), buffer_mod.paddedSize(16));
}

test "descriptor rules name what is wrong" {
    if (!errors.validation) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const max: u64 = 1 << 20;
    try t.expect(buffer_mod.descriptorProblem(&buf, copy_dst, 16, false, max) == null);
    try t.expect(buffer_mod.descriptorProblem(&buf, copy_dst, 17, false, max) == null); // only mapped-at-creation needs a multiple of 4
    try t.expectEqualStrings("the usage is empty", buffer_mod.descriptorProblem(&buf, 0, 16, false, max).?);
    try t.expectEqualStrings("the usage 0x1008 has bits that name no buffer usage", buffer_mod.descriptorProblem(&buf, 0x1000 | copy_dst, 16, false, max).?);
    try t.expectEqualStrings("MAP_READ can only be combined with COPY_DST", buffer_mod.descriptorProblem(&buf, map_read | copy_src, 16, false, max).?);
    try t.expect(buffer_mod.descriptorProblem(&buf, map_read | copy_dst, 16, false, max) == null);
    try t.expectEqualStrings("MAP_WRITE can only be combined with COPY_SRC", buffer_mod.descriptorProblem(&buf, map_write | copy_dst, 16, false, max).?);
    try t.expect(buffer_mod.descriptorProblem(&buf, map_write | copy_src, 16, false, max) == null);
    try t.expectEqualStrings("the size 6 is not a multiple of 4, which mappedAtCreation requires", buffer_mod.descriptorProblem(&buf, copy_dst, 6, true, max).?);
    try t.expectEqualStrings("the size 2097152 is above the device's maxBufferSize 1048576", buffer_mod.descriptorProblem(&buf, copy_dst, 2 << 20, false, max).?);
}

test "map rules name what is wrong" {
    if (!errors.validation) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const usage = map_read | copy_dst;
    try t.expect(buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Read, 8, 16) == null);
    try t.expectEqualStrings("the range 8..72 is not inside the buffer's 64 bytes", buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Read, 8, 64).?);
    try t.expectEqualStrings("the range 72..72 is not inside the buffer's 64 bytes", buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Read, 72, 0).?);
    try t.expectEqualStrings("the mode must be exactly one of Read and Write", buffer_mod.mapProblem(&buf, usage, 64, 0, 0, 16).?);
    try t.expectEqualStrings("the mode must be exactly one of Read and Write", buffer_mod.mapProblem(&buf, usage, 64, 3, 0, 16).?);
    try t.expectEqualStrings("Write needs a buffer with the MAP_WRITE usage", buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Write, 0, 16).?);
    try t.expectEqualStrings("Read needs a buffer with the MAP_READ usage", buffer_mod.mapProblem(&buf, map_write | copy_src, 64, c.WGPUMapMode_Read, 0, 16).?);
    try t.expectEqualStrings("the offset 4 is not a multiple of 8", buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Read, 4, 16).?);
    try t.expectEqualStrings("the size 6 is not a multiple of 4", buffer_mod.mapProblem(&buf, usage, 64, c.WGPUMapMode_Read, 0, 6).?);
}

// ---------------------------------------------------------------- creation

test "a buffer reports its size, is zero-initialised and maps" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const b = rig.buffer(map_read | copy_dst, 24);
    try t.expectEqual(@as(u64, 24), port.wgpuBufferGetSize(b));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, vc.VK_BUFFER_USAGE_TRANSFER_DST_BIT), fake.seen.last_buffer_usage);
    var rec: MapRecord = .{};
    rig.map(b, c.WGPUMapMode_Read, 0, 24, &rec, process);
    try t.expectEqual(@as(u32, 0), rec.calls); // never inside the call
    rig.pump();
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
    try t.expectEqualSlices(u8, &@as([24]u8, @splat(0)), Rig.bytes(b, 0, 24).?); // the fake poisons fresh memory with 0xAA
    port.wgpuBufferUnmap(b);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "an invalid descriptor gives an invalid buffer that keeps its size, and using it is an error" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const bad = rig.buffer(0, 16);
    try t.expect(bad != null);
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    try t.expectEqualStrings("In wgpuDeviceCreateBuffer: the usage is empty", rig.lastError());
    try t.expectEqual(@as(u64, 16), port.wgpuBufferGetSize(bad));
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    rig.write(bad, 0, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer is invalid", rig.lastError());
    var rec: MapRecord = .{};
    rig.map(bad, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expectEqualStrings("In wgpuBufferMapAsync: the buffer is invalid", rig.lastError());
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), rec.status);
    try t.expectEqualStrings("the buffer is invalid", rec.message());
    const errs = rig.errorCount();
    port.wgpuBufferUnmap(bad);
    try t.expectEqual(errs + 1, rig.errorCount()); // unmapping an invalid buffer is an error too
    port.wgpuBufferDestroy(bad); // nothing to free, nothing to report
    try t.expectEqual(errs + 1, rig.errorCount());
    try t.expect(port.wgpuBufferGetMappedRange(bad, 0, 4) == null);
    port.wgpuBufferRelease(bad);
    try rig.deinit();
}

test "a buffer above maxBufferSize or with a bad mapped-at-creation size is invalid" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const huge = rig.buffer(copy_dst, rig.device.limits.maxBufferSize + 4);
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    const odd = rig.mappedBuffer(copy_dst, 6);
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    try t.expect(port.wgpuBufferGetMappedRange(odd, 0, 4) == null);
    port.wgpuBufferRelease(huge);
    port.wgpuBufferRelease(odd);
    try rig.deinit();
}

test "creating a buffer on a lost device gives an invalid buffer silently" {
    var rig: Rig = undefined;
    try rig.init(.{});
    rig.device.mutex.lock();
    _ = rig.device.loseLocked(c.WGPUDeviceLostReason_Unknown, .init("test"));
    rig.device.mutex.unlock();
    const b = rig.buffer(copy_dst, 16);
    try t.expect(b != null);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    rig.write(b, 0, "abcd"); // silent no-ops
    rig.copy(b, 0, b, 4, 4);
    var rec: MapRecord = .{};
    rig.map(b, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "memory comes from the class's type, dedicated when the driver prefers it" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const local = rig.buffer(c.WGPUBufferUsage_Storage, 64);
    try t.expectEqual(@as(u32, 0), fake.seen.last_memory_type);
    const upload = rig.buffer(map_write | copy_src, 64);
    try t.expectEqual(@as(u32, 1), fake.seen.last_memory_type);
    const readback = rig.buffer(map_read | copy_dst, 64);
    try t.expectEqual(@as(u32, 2), fake.seen.last_memory_type);
    try t.expectEqual(@as(u32, 3), fake.seen.memory_allocs);
    const second = rig.buffer(c.WGPUBufferUsage_Storage, 64); // shares the block
    try t.expectEqual(@as(u32, 3), fake.seen.memory_allocs);
    for ([_]c.WGPUBuffer{ local, upload, readback, second }) |b| port.wgpuBufferRelease(b);
    try rig.deinit();

    try rig.init(.{ .prefer_dedicated = true });
    const dedicated = rig.buffer(copy_dst, 64);
    try t.expectEqual(@as(u32, 1), fake.seen.dedicated_allocs);
    try t.expectEqual(@as(u64, 64), fake.seen.last_memory_size);
    port.wgpuBufferRelease(dedicated);
    try rig.deinit();
}

test "memory the driver cannot give makes an invalid buffer and an out-of-memory error" {
    var rig: Rig = undefined;
    try rig.init(.{ .type_bits = 0 }); // no type fits
    const b = rig.buffer(copy_dst, 64);
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    try t.expect(std.mem.startsWith(u8, rig.lastError(), "In wgpuDeviceCreateBuffer: cannot create a buffer of 64 bytes: OutOfDeviceMemory"));
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

// ---------------------------------------------------------------- mapped at creation

test "a buffer mapped at creation in host memory is written through the mapping and keeps what was written" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const b = rig.mappedBuffer(copy_src | copy_dst, 16);
    const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(b, 0, 16).?);
    try t.expectEqual(@as(u8, 0), p[5]); // zero-initialised
    @memcpy(p[0..4], "wxyz");
    try t.expect(port.wgpuBufferGetConstMappedRange(b, 8, 8) != null);
    port.wgpuBufferUnmap(b);
    try t.expect(port.wgpuBufferGetMappedRange(b, 0, 16) == null); // no longer mapped
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(b, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqualStrings("wxyz", Rig.bytes(rb, 0, 4).?);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(b);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "a buffer mapped at creation in memory the CPU cannot see goes through a staging copy at unmap" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const b = rig.mappedBuffer(copy_src | copy_dst, 16);
    const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(b, 0, 16).?);
    try t.expectEqual(@as(u8, 0), p[0]);
    @memcpy(p[0..8], "stagedok");
    try t.expectEqual(@as(u32, 0), gpu.log.copies);
    port.wgpuBufferUnmap(b);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(b, 0, rb, 0, 16);
    try t.expectEqual(@as(u32, 2), fake.seen.last_submit_cmds); // the upload rides in the same submission
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqualStrings("stagedok", Rig.bytes(rb, 0, 8).?);
    try t.expectEqual(@as(u8, 0), Rig.bytes(rb, 0, 16).?[8]);
    try t.expectEqual(@as(u32, 0), gpu.log.fills); // the staging copy covers the whole buffer
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(b);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "releasing a staging-mapped buffer without unmapping frees its staging memory" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const b = rig.mappedBuffer(copy_dst, 16);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "memory the CPU cannot see is zeroed with a fill in pending writes" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const b = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(b, 0, rb, 0, 16);
    try t.expectEqual(@as(u32, 1), gpu.log.fills);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), Rig.bytes(rb, 0, 16).?);
    // fill (a write) then the copy's read: one barrier for the read, and the host barrier
    try t.expect(fake.seen.barrier_calls >= 2);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(b);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

// ---------------------------------------------------------------- writeBuffer

test "writeBuffer goes through staging into pending writes that the next submission carries first" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const b = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.write(b, 4, "data");
    try t.expectEqual(@as(u32, 0), fake.seen.submits); // nothing goes out until something needs it
    rig.copy(b, 0, rb, 0, 16);
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    try t.expectEqual(@as(u32, 2), fake.seen.last_submit_cmds);
    try t.expectEqual(@as(u32, 2), gpu.log.copies);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqualStrings("data", Rig.bytes(rb, 0, 16).?[4..8]);
    try t.expectEqual(@as(u8, 0), Rig.bytes(rb, 0, 16).?[0]);
    try t.expect(fake.seen.host_barriers >= 1); // the readback buffer is written by the GPU
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(b);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "poll and mapAsync send pending writes, and writes to a readback buffer are made visible to the host" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 8);
    rig.write(rb, 0, "12345678");
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    try t.expectEqual(@as(u32, 1), fake.seen.last_submit_cmds);
    try t.expectEqual(@as(u32, 1), fake.seen.host_barriers);
    rig.write(rb, 0, "abcdefgh");
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 8, &rec, process); // the write must land before the map
    try t.expectEqual(@as(u32, 2), fake.seen.submits);
    rig.pump();
    try t.expectEqualStrings("abcdefgh", Rig.bytes(rb, 0, 8).?);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "writeBuffer rules" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const b = rig.buffer(copy_dst, 16);
    const nodst = rig.buffer(copy_src, 16);
    rig.write(b, 0, "abcdefghijklmnop");
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    rig.write(b, 4, "ab");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the offset 4 and the size 2 must be multiples of 4", rig.lastError());
    rig.write(b, 2, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the offset 2 and the size 4 must be multiples of 4", rig.lastError());
    rig.write(b, 12, "abcdefgh");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the write of 8 bytes at offset 12 runs past the buffer's 16 bytes", rig.lastError());
    rig.write(b, 20, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the write of 4 bytes at offset 20 runs past the buffer's 16 bytes", rig.lastError());
    rig.write(nodst, 0, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer lacks the COPY_DST usage", rig.lastError());
    try t.expectEqual(@as(usize, 5), rig.errorCount());
    rig.write(b, 0, ""); // empty: fine
    try t.expectEqual(@as(usize, 5), rig.errorCount());
    port.wgpuBufferRelease(b);
    port.wgpuBufferRelease(nodst);
    try rig.deinit();
}

test "writeBuffer to a buffer of another device is an error" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    var second: dt.DeviceResult = .{};
    const desc = second.descriptor(null);
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, second.info(process));
    rig.pump();
    const other = second.devicePtr();
    const d: c.WGPUBufferDescriptor = .{ .usage = copy_dst, .size = 16 };
    const b = port.wgpuDeviceCreateBuffer(object.handleOf(c.WGPUDevice, other), &d);
    rig.write(b, 0, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer belongs to another device", rig.lastError());
    port.wgpuBufferRelease(b);
    other.releasePublic();
    try rig.deinit();
}

// ---------------------------------------------------------------- encoder and submit

test "copy rules are reported at finish, which returns an invalid command buffer" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const nosrc = rig.buffer(copy_dst, 16);
    const nodst = rig.buffer(copy_src, 16);
    const bad = rig.buffer(0, 16);
    const rules = [_]struct { src: c.WGPUBuffer, so: u64, dst: c.WGPUBuffer, do: u64, size: u64, text: []const u8 }{
        .{ .src = a, .so = 0, .dst = a, .do = 8, .size = 4, .text = "the source and destination are the same buffer" },
        .{ .src = nosrc, .so = 0, .dst = a, .do = 0, .size = 4, .text = "the source buffer lacks the COPY_SRC usage" },
        .{ .src = a, .so = 0, .dst = nodst, .do = 0, .size = 4, .text = "the destination buffer lacks the COPY_DST usage" },
        .{ .src = a, .so = 2, .dst = nosrc, .do = 0, .size = 4, .text = "the offsets 2 and 0 and the size 4 must be multiples of 4" },
        .{ .src = a, .so = 0, .dst = nosrc, .do = 4, .size = 6, .text = "the offsets 0 and 4 and the size 6 must be multiples of 4" },
        .{ .src = a, .so = 12, .dst = nosrc, .do = 0, .size = 8, .text = "the copy of 8 bytes at offset 12 runs past the source buffer's 16 bytes" },
        .{ .src = a, .so = 0, .dst = nosrc, .do = 12, .size = 8, .text = "the copy of 8 bytes at offset 12 runs past the destination buffer's 16 bytes" },
        .{ .src = bad, .so = 0, .dst = nosrc, .do = 0, .size = 4, .text = "the source buffer is invalid" },
        .{ .src = a, .so = 0, .dst = bad, .do = 0, .size = 4, .text = "the destination buffer is invalid" },
    };
    for (rules) |r| {
        const before = rig.errorCount();
        const enc = rig.encoder();
        port.wgpuCommandEncoderCopyBufferToBuffer(enc, r.src, r.so, r.dst, r.do, r.size);
        try t.expectEqual(before, rig.errorCount()); // nothing yet: the encoder keeps it
        port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, nosrc, 0, 4); // swallowed
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        try t.expect(cb != null);
        try t.expectEqual(before + 1, rig.errorCount());
        var msg: [300]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&msg, "In wgpuCommandEncoderFinish: {s}", .{r.text}), rig.lastError());
        const subs = fake.seen.submits;
        port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        try t.expectEqualStrings("In wgpuQueueSubmit: a command buffer is invalid (its encoder reported an error at finish)", rig.lastError());
        try t.expectEqual(subs, fake.seen.submits);
        port.wgpuCommandBufferRelease(cb);
        port.wgpuCommandEncoderRelease(enc);
    }
    for ([_]c.WGPUBuffer{ a, nosrc, nodst, bad }) |b| port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "an encoder finishes once, takes no commands after, and a valid one submits once" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 0); // an empty copy is valid and records nothing for Vulkan
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 4, 8);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 4, 8);
    try t.expectEqualStrings("In wgpuCommandEncoderCopyBufferToBuffer: the encoder was already finished", rig.lastError());
    const cb2 = port.wgpuCommandEncoderFinish(enc, null);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the encoder was already finished", rig.lastError());
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    port.wgpuQueueSubmit(rig.queue, 2, &[_]c.WGPUCommandBuffer{ cb, cb });
    if (errors.validation) {
        try t.expectEqualStrings("In wgpuQueueSubmit: a command buffer was already submitted", rig.lastError());
        try t.expectEqual(@as(u32, 0), fake.seen.submits);
    }
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    try t.expectEqual(@as(u32, 1), gpu.log.copies);
    const errs = rig.errorCount();
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb}); // again
    try t.expectEqual(errs + 1, rig.errorCount());
    try t.expectEqualStrings("In wgpuQueueSubmit: a command buffer was already submitted", rig.lastError());
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    for ([_]c.WGPUCommandBuffer{ cb, cb2 }) |x| port.wgpuCommandBufferRelease(x);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "an encoder released unfinished drops what it recorded" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 4, 8);
    port.wgpuCommandEncoderRelease(enc);
    const empty = rig.encoder();
    const cb = port.wgpuCommandEncoderFinish(empty, null); // an empty buffer submits
    port.wgpuCommandEncoderRelease(empty);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "a command buffer released without being submitted drops its references" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 4, 8);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try t.expectEqual(@as(i32, 2), fake.seen.live_buffers); // the command buffer keeps them
    port.wgpuCommandBufferRelease(cb);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    try rig.deinit();
}

test "submit refuses a destroyed or mapped buffer and submits nothing from the call" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(map_read | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    var rec: MapRecord = .{};
    rig.map(b, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqualStrings("In wgpuQueueSubmit: a command uses a buffer that is mapped or has a map pending", rig.lastError());
    rig.pump();
    port.wgpuBufferUnmap(b);
    port.wgpuBufferDestroy(a);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqualStrings("In wgpuQueueSubmit: a command uses a buffer, but the buffer was destroyed", rig.lastError());
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    // the same command buffer in a good call alongside a destroyed one: nothing at all goes out
    port.wgpuQueueSubmit(rig.queue, 0, null); // an empty submit is fine
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "submit takes more than sixteen command buffers" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    var cbs: [20]c.WGPUCommandBuffer = undefined;
    for (&cbs) |*slot| {
        const enc = rig.encoder();
        port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16);
        slot.* = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuCommandEncoderRelease(enc);
    }
    port.wgpuQueueSubmit(rig.queue, cbs.len, &cbs);
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    try t.expectEqual(@as(u32, 20), gpu.log.copies);
    for (cbs) |cb| port.wgpuCommandBufferRelease(cb);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "barriers: a read after a write is ordered, a read after a read is not, and the host sees GPU writes to readback buffers" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    const c2 = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16); // a read for the first time, b written for the first time
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, c2, 0, 16); // a read again: nothing; c2 first write: nothing
    const barriers_before = fake.seen.memory_barriers;
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, b, 0, c2, 0, 16); // b: read after write; c2: write after write
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqual(barriers_before + 2, fake.seen.memory_barriers);
    try t.expectEqual(@as(u32, 1), fake.seen.barrier_calls); // only the third copy needed one, with both barriers in it
    try t.expectEqual(@as(u32, 0), fake.seen.host_barriers);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT), fake.seen.last_barrier_dst_stage);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    for ([_]c.WGPUBuffer{ a, b, c2 }) |x| port.wgpuBufferRelease(x);
    try rig.deinit();
}

// ---------------------------------------------------------------- map state machine

test "mapAsync fires at processEvents when there is no GPU work, and waits for the serial when there is" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqual(@as(u32, 0), rec.calls); // the GPU has not finished
    fake.config.counter_value = fake.seen.last_signal - 1;
    rig.pump();
    try t.expectEqual(@as(u32, 0), rec.calls);
    fake.config.counter_value = fake.seen.last_signal;
    rig.pump();
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
    rig.pump();
    try t.expectEqual(@as(u32, 1), rec.calls); // once
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "poll fires the maps of its device, waiting for the GPU first" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expectEqual(@as(u32, 0), rec.calls);
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0); // the fake's wait raises the timeline
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(u64, 1), fake.seen.wait_value);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "an AllowSpontaneous map fires as soon as the buffer is ready, inside the call that finds it so" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, spontaneous);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

fn probeNothing() void {}

test "unmap of a pending map fires Aborted inside the call, once, and the stale queued entry does nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 16);
    var first: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &first, process);
    port.wgpuBufferUnmap(rb);
    try t.expectEqual(@as(u32, 1), first.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), first.status);
    try t.expectEqualStrings("the buffer was unmapped", first.message());
    // a new map before the old entry is pumped: the old entry must not resolve it
    var second: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &second, process);
    rig.pump();
    try t.expectEqual(@as(u32, 1), first.calls);
    try t.expectEqual(@as(u32, 1), second.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), second.status);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "unmap of a map still waiting for the GPU removes it from the wait list" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expectEqual(@as(usize, 1), rig.device.waiting_maps.items.len);
    port.wgpuBufferUnmap(rb);
    try t.expectEqual(@as(usize, 0), rig.device.waiting_maps.items.len);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "releasing a buffer with a pending map fires Aborted inside the release, and the buffer is freed" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuBufferRelease(rb);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    try t.expectEqualStrings("the buffer was released", rec.message());
    port.wgpuBufferRelease(a);
    fake.config.counter_value = fake.seen.last_signal;
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    try rig.deinit();
}

test "releasing a buffer whose map is queued aborts it and the queued entry then drops its reference" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuBufferRelease(rb);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    try t.expectEqual(@as(i32, 1), fake.seen.live_buffers); // the queued entry still holds it
    rig.pump();
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    try rig.deinit();
}

test "a map callback can call back into the API and runs with no lock held" {
    const Probe = struct {
        var dev: ?*device_mod.Device = null;
        var free: bool = false;
        fn check() void {
            const d = dev.?;
            free = d.mutex.tryLock();
            if (free) d.mutex.unlock();
        }
    };
    var rig: Rig = undefined;
    try rig.init(.{});
    Probe.dev = rig.device;
    const rb = rig.buffer(map_read | copy_dst, 16);
    var rec: MapRecord = .{ .probe = Probe.check };
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expect(Probe.free);
    Probe.free = false;
    port.wgpuBufferUnmap(rb);
    var again: MapRecord = .{ .probe = Probe.check };
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &again, process);
    port.wgpuBufferUnmap(rb); // Aborted, from unmap
    try t.expect(Probe.free);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "destroy aborts a pending map and frees the memory when the GPU is done with it" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuBufferDestroy(rb);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    try t.expectEqualStrings("the buffer was destroyed", rec.message());
    try t.expectEqual(@as(i32, 2), fake.seen.live_buffers); // the GPU may still be using it
    port.wgpuBufferDestroy(rb); // again: nothing
    var again: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &again, process);
    try t.expectEqualStrings("In wgpuBufferMapAsync: the buffer was destroyed", rig.lastError());
    port.wgpuBufferUnmap(rb); // no error for a destroyed buffer
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    fake.config.counter_value = fake.seen.last_signal;
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 1), fake.seen.live_buffers);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(a);
    try rig.deinit();
}

test "a map on a mapped or pending buffer is an error, and so are the range and mode rules" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 64);
    const wb = rig.buffer(map_write | copy_src, 64);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    var dup: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &dup, process); // already pending
    try t.expectEqualStrings("In wgpuBufferMapAsync: the buffer is already mapped or has a map pending", rig.lastError());
    rig.pump();
    try t.expectEqual(@as(u32, 1), dup.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), dup.status);
    var mapped: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &mapped, process); // already mapped
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    rig.pump();
    port.wgpuBufferUnmap(rb);

    const cases = [_]struct { buf: c.WGPUBuffer, mode: u64, offset: usize, size: usize, text: []const u8 }{
        .{ .buf = rb, .mode = c.WGPUMapMode_Write, .offset = 0, .size = 16, .text = "Write needs a buffer with the MAP_WRITE usage" },
        .{ .buf = wb, .mode = c.WGPUMapMode_Read, .offset = 0, .size = 16, .text = "Read needs a buffer with the MAP_READ usage" },
        .{ .buf = rb, .mode = 0, .offset = 0, .size = 16, .text = "the mode must be exactly one of Read and Write" },
        .{ .buf = rb, .mode = 3, .offset = 0, .size = 16, .text = "the mode must be exactly one of Read and Write" },
        .{ .buf = rb, .mode = c.WGPUMapMode_Read, .offset = 4, .size = 16, .text = "the offset 4 is not a multiple of 8" },
        .{ .buf = rb, .mode = c.WGPUMapMode_Read, .offset = 0, .size = 6, .text = "the size 6 is not a multiple of 4" },
        .{ .buf = rb, .mode = c.WGPUMapMode_Read, .offset = 8, .size = 64, .text = "the range 8..72 is not inside the buffer's 64 bytes" },
        .{ .buf = rb, .mode = c.WGPUMapMode_Read, .offset = 72, .size = std.math.maxInt(usize), .text = "the range 72..72 is not inside the buffer's 64 bytes" },
    };
    for (cases) |case| {
        var r: MapRecord = .{};
        rig.map(case.buf, case.mode, case.offset, case.size, &r, process);
        var msg: [300]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&msg, "In wgpuBufferMapAsync: {s}", .{case.text}), rig.lastError());
        rig.pump();
        try t.expectEqual(@as(u32, 1), r.calls);
        try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), r.status);
        try t.expectEqualStrings(case.text, r.message());
    }
    // the whole-size sentinel maps the rest of the buffer
    var whole: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 8, std.math.maxInt(usize), &whole, process);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), whole.status);
    try t.expect(Rig.bytes(rb, 8, 56) != null);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(wb);
    try rig.deinit();
}

test "getMappedRange: state, mode, alignment and range" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 64);
    const wb = rig.buffer(map_write | copy_src, 64);
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 0, 16) == null); // not mapped
    var r: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 8, 32, &r, process);
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 8, 32) == null); // still pending
    rig.pump();
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 8, 32) != null);
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 8, std.math.maxInt(usize)) != null); // to the end of the mapping
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 16, 16) != null);
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 0, 16) == null); // before the mapped range
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 48, 8) == null); // past it
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 8, 40) == null); // runs past it
    try t.expect(port.wgpuBufferGetConstMappedRange(rb, 72, 0) == null);
    if (errors.validation) {
        try t.expect(port.wgpuBufferGetConstMappedRange(rb, 12, 8) == null); // offset not a multiple of 8
        try t.expect(port.wgpuBufferGetConstMappedRange(rb, 8, 6) == null); // size not a multiple of 4
    }
    try t.expect(port.wgpuBufferGetMappedRange(rb, 8, 32) == null); // a read mapping is not writable
    port.wgpuBufferUnmap(rb);
    var w: MapRecord = .{};
    rig.map(wb, c.WGPUMapMode_Write, 0, 64, &w, process);
    rig.pump();
    const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(wb, 0, 64).?);
    @memcpy(p[0..4], "mapw");
    try t.expect(port.wgpuBufferGetConstMappedRange(wb, 0, 64) != null);
    port.wgpuBufferUnmap(wb);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(wb);
    try rig.deinit();
}

test "a write map's contents reach the GPU" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const wb = rig.buffer(map_write | copy_src, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    var w: MapRecord = .{};
    rig.map(wb, c.WGPUMapMode_Write, 0, 16, &w, process);
    rig.pump();
    @memcpy(@as([*]u8, @ptrCast(port.wgpuBufferGetMappedRange(wb, 0, 16).?))[0..5], "hello");
    port.wgpuBufferUnmap(wb);
    rig.copy(wb, 0, rb, 0, 16);
    var r: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &r, process);
    rig.pump();
    try t.expectEqualStrings("hello", Rig.bytes(rb, 0, 8).?[0..5]);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(wb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "non-coherent memory is invalidated when a read map completes and flushed at unmap, rounded to the atom size" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{noncoherent()} });
    const rb = rig.buffer(map_read | copy_dst, 100); // lands in the non-coherent cached type
    var r: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 8, 40, &r, process);
    try t.expectEqual(@as(u32, 0), fake.seen.invalidates);
    rig.pump();
    try t.expectEqual(@as(u32, 1), fake.seen.invalidates);
    try t.expectEqual(@as(u64, 0), fake.seen.last_flush_offset); // rounded down to 64
    try t.expectEqual(@as(u64, 64), fake.seen.last_flush_size); // 8..48 rounds to 0..64
    port.wgpuBufferUnmap(rb);
    const at_create = fake.seen.flushes; // the zero-fill of each new buffer
    try t.expectEqual(@as(u32, 1), at_create);
    const lb = rig.mappedBuffer(copy_src | copy_dst, 100); // device-local type, host-visible but not coherent
    @memcpy(@as([*]u8, @ptrCast(port.wgpuBufferGetMappedRange(lb, 0, 100).?))[0..4], "flsh");
    port.wgpuBufferUnmap(lb);
    try t.expectEqual(at_create + 2, fake.seen.flushes); // its zero-fill and the unmap
    try t.expectEqual(@as(u64, 128), fake.seen.last_flush_size);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(lb);
    try rig.deinit();
}

// ---------------------------------------------------------------- loss, hang and teardown

test "a hung submission loses the device, but nothing it may still be using is freed until the GPU has finished" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false, .wait_result = vc.VK_TIMEOUT });
    rig.device.hang_timeout_ms = 3;
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    try t.expect(rig.device.isLost());
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    try t.expectEqualStrings("the device is lost", rec.message());
    try t.expectEqual(@as(u64, 3 * std.time.ns_per_ms), fake.seen.wait_timeout_ns);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 2), fake.seen.live_buffers); // the GPU never said it was done: its buffers stay
    try t.expectEqual(@as(u32, 0), gpu.log.violations);
    fake.config.counter_value = fake.seen.last_signal; // it was only slow
    fake.config.wait_result = vc.VK_SUCCESS;
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers);
    try rig.deinit();
    try t.expect(fake.seen.idle_waits >= 1); // the device is destroyed only after the queue drained
}

test "the last public release waits for a hung GPU again, and the device is destroyed only after it drained" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false, .wait_result = vc.VK_TIMEOUT });
    rig.device.hang_timeout_ms = 3;
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    rig.copy(a, 0, b, 0, 16);
    try t.expect(port.wgpuDevicePoll(rig.dev, 1, null) != 0);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    fake.config.wait_result = vc.VK_SUCCESS; // the quiesce at the last release waits again, and this time the GPU is there
    try rig.deinit();
}

test "a failed queue submit loses the device and reports it once" {
    var rig: Rig = undefined;
    try rig.init(.{ .fail_result = vc.VK_ERROR_DEVICE_LOST });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    rig.write(a, 0, "abcd");
    // The copy allocates and begins a command buffer, ends the pending one and its own, then submits.
    fake.config.fail_at = fake.seen.counted_calls + 4;
    rig.copy(a, 0, b, 0, 16);
    try t.expect(fake.seen.failed_a_call);
    try t.expect(rig.device.isLost());
    rig.pump();
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    try t.expectEqual(@as(c.WGPUDeviceLostReason, c.WGPUDeviceLostReason_Unknown), rig.dev_result.lost_reason);
    const subs = fake.seen.submits;
    rig.copy(a, 0, b, 0, 16); // silent no-op from now on
    try t.expectEqual(subs, fake.seen.submits);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "releasing the device with submissions still outstanding retires them and frees every buffer" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    rig.write(a, 0, "abcd"); // pending
    rig.copy(a, 0, b, 0, 16);
    rig.write(b, 0, "abcd"); // pending again, never flushed
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try t.expectEqual(@as(i32, 2 + 1 + 1), fake.seen.live_buffers); // a, b and the two staging buffers
    try rig.deinit(); // the last public release flushes, waits and retires
}

test "poll with pending writes and nothing waiting still returns whether the queue is idle" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const b = rig.buffer(copy_dst, 16);
    rig.write(b, 0, "abcd");
    try t.expect(port.wgpuDevicePoll(rig.dev, 0, null) == 0); // submitted, not finished
    fake.config.counter_value = fake.seen.last_signal;
    try t.expect(port.wgpuDevicePoll(rig.dev, 0, null) != 0);
    try t.expectEqual(@as(i32, 1), fake.seen.live_buffers); // the staging buffer went with its serial
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "releasing the instance cancels a queued map callback once" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const rb = rig.buffer(map_read | copy_dst, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, rig.inst));
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_CallbackCancelled), rec.status);
    try t.expectEqual(@as(u32, 1), rec.calls);
    port.wgpuBufferRelease(rb); // the map is already resolved: no second callback
    try t.expectEqual(@as(u32, 1), rec.calls);
    port.wgpuQueueRelease(rig.queue);
    port.wgpuDeviceRelease(rig.dev);
    port.wgpuAdapterRelease(rig.adapter);
    try expectNothingLive();
}

test "a map that waits for the GPU when the instance is released is cancelled when it becomes ready" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, rig.inst));
    try t.expectEqual(@as(u32, 0), rec.calls);
    fake.config.counter_value = fake.seen.last_signal;
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_CallbackCancelled), rec.status);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    port.wgpuQueueRelease(rig.queue);
    port.wgpuDeviceRelease(rig.dev);
    port.wgpuAdapterRelease(rig.adapter);
    try expectNothingLive();
}

test "a device loss found while mapAsync sends the pending writes aborts the map and is reported once" {
    var rig: Rig = undefined;
    try rig.init(.{ .fail_result = vc.VK_ERROR_DEVICE_LOST });
    const rb = rig.buffer(map_read | copy_dst, 8);
    rig.write(rb, 0, "abcdefgh");
    fake.config.fail_at = fake.seen.counted_calls + 1; // the end of the pending buffer, then the submit
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 8, &rec, process);
    try t.expect(rig.device.isLost());
    rig.pump();
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "an empty submit sends pending writes, and a loss it finds is reported" {
    var rig: Rig = undefined;
    try rig.init(.{ .fail_result = vc.VK_ERROR_DEVICE_LOST });
    const b = rig.buffer(copy_dst, 8);
    rig.write(b, 0, "abcdefgh");
    fake.config.fail_at = fake.seen.counted_calls + 1;
    port.wgpuQueueSubmit(rig.queue, 0, null);
    try t.expect(rig.device.isLost());
    rig.pump();
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "a loss while a mapped-at-creation buffer uploads its staging copy is reported, and the buffer frees" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()}, .fail_result = vc.VK_ERROR_DEVICE_LOST });
    const b = rig.mappedBuffer(copy_dst, 16);
    fake.config.fail_at = fake.seen.counted_calls; // allocating the pending command buffer
    port.wgpuBufferUnmap(b);
    try t.expect(rig.device.isLost());
    rig.pump();
    try t.expectEqual(@as(usize, 1), rig.dev_result.lost_calls);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "a failed invalidate ends the read map with an error status and leaves the buffer unmapped" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{noncoherent()} });
    const rb = rig.buffer(map_read | copy_dst, 64);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 64, &rec, process);
    fake.config.fail_at = fake.seen.counted_calls; // the invalidate is the first counted call from here
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), rec.status);
    try t.expectEqualStrings("cannot invalidate the mapped range: OutOfDeviceMemory", rec.message());
    try t.expect(Rig.bytes(rb, 0, 64) == null);
    var again: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 64, &again, process); // the buffer can be mapped again
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), again.status);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "a failed flush at unmap is reported" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{noncoherent()} });
    const lb = rig.mappedBuffer(copy_src | copy_dst, 64); // host-visible, not coherent
    fake.config.fail_at = fake.seen.counted_calls;
    port.wgpuBufferUnmap(lb);
    try t.expectEqualStrings("In wgpuBufferUnmap: cannot flush the mapped range: OutOfDeviceMemory", rig.lastError());
    port.wgpuBufferRelease(lb);
    try rig.deinit();
}

/// Makes the instance's next ready-list push allocate (and so be able to fail).
fn forgetReadyCapacity(rig: *Rig) void {
    rig.inst.ready.deinit(rig.inst.allocator());
    rig.inst.ready = .{};
}

test "a map that cannot be queued for want of memory fires once with an error and the buffer can map again" {
    var failing: FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    var rig: Rig = undefined;
    try rig.initOn(.{}, failing.allocator(), false);
    const rb = rig.buffer(map_read | copy_dst, 16);
    forgetReadyCapacity(&rig);
    failing.fail_at = failing.index;
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expect(failing.failed);
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), rec.status);
    try t.expectEqualStrings("out of memory", rec.message());
    var again: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &again, process);
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), again.status);
    port.wgpuBufferUnmap(rb);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "a map that cannot even wait for the GPU for want of memory is an out-of-memory error" {
    var failing: FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    var rig: Rig = undefined;
    try rig.initOn(.{ .auto_complete = false }, failing.allocator(), false);
    const a = rig.buffer(copy_src | copy_dst, 16);
    const rb = rig.buffer(map_read | copy_dst, 16);
    rig.copy(a, 0, rb, 0, 16);
    failing.fail_at = failing.index; // the wait list's first allocation
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    try t.expect(failing.failed);
    try t.expectEqualStrings("In wgpuBufferMapAsync: cannot start the map: OutOfMemory", rig.lastError());
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), rec.status);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "an error-status map callback that cannot be queued fires with an error, and one still queued when the instance goes is cancelled" {
    var failing: FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    var rig: Rig = undefined;
    try rig.initOn(.{}, failing.allocator(), false);
    const b = rig.buffer(map_read | copy_dst, 16);
    port.wgpuBufferDestroy(b);
    forgetReadyCapacity(&rig);
    failing.fail_at = failing.index;
    var oom: MapRecord = .{};
    rig.map(b, c.WGPUMapMode_Read, 0, 16, &oom, process); // a destroyed buffer: the callback is the error status
    try t.expectEqual(@as(u32, 1), oom.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Error), oom.status);
    try t.expectEqualStrings("out of memory", oom.message());
    var queued: MapRecord = .{};
    rig.map(b, c.WGPUMapMode_Read, 0, 16, &queued, process);
    try t.expectEqual(@as(u32, 0), queued.calls);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, rig.inst));
    try t.expectEqual(@as(u32, 1), queued.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_CallbackCancelled), queued.status);
    try t.expectEqualStrings("the instance was released", queued.message());
    port.wgpuBufferRelease(b);
    port.wgpuQueueRelease(rig.queue);
    port.wgpuDeviceRelease(rig.dev);
    port.wgpuAdapterRelease(rig.adapter);
    try expectNothingLive();
}

test "no feature is reported for the adapter or the device yet" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try t.expectEqual(@as(u32, 0), port.wgpuAdapterHasFeature(rig.adapter, c.WGPUFeatureName_TimestampQuery));
    try t.expectEqual(@as(u32, 0), port.wgpuDeviceHasFeature(rig.dev, c.WGPUFeatureName_TimestampQuery));
    try rig.deinit();
}

test "after the last public device release a map is aborted and an upload is dropped, so nothing outlives the device" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const rb = rig.buffer(map_read | copy_dst, 16);
    const m = rig.mappedBuffer(copy_dst, 16); // staging: unmap would record an upload
    port.wgpuQueueRelease(rig.queue);
    port.wgpuDeviceRelease(rig.dev); // the buffers keep the device object alive, the public handles are gone
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.pump();
    try t.expectEqual(@as(u32, 1), rec.calls);
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Aborted), rec.status);
    try t.expectEqualStrings("the device was released", rec.message());
    port.wgpuBufferUnmap(m);
    try t.expectEqual(@as(usize, 0), rig.device.pending.refs.items.len);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(m);
    port.wgpuAdapterRelease(rig.adapter);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, rig.inst));
    try expectNothingLive();
}

test "writeBuffer to a mapped or map-pending buffer is refused and changes nothing" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const rb = rig.buffer(map_read | copy_dst, 16);
    var rec: MapRecord = .{};
    rig.map(rb, c.WGPUMapMode_Read, 0, 16, &rec, process);
    rig.write(rb, 0, "abcd"); // the map is pending
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer is mapped or has a map pending", rig.lastError());
    rig.pump();
    try t.expectEqual(@as(c.WGPUMapAsyncStatus, c.WGPUMapAsyncStatus_Success), rec.status);
    rig.write(rb, 0, "abcd"); // the map is done
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer is mapped or has a map pending", rig.lastError());
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), Rig.bytes(rb, 0, 16).?); // the CPU's view is untouched
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    port.wgpuBufferUnmap(rb);
    rig.write(rb, 0, "abcd");
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    port.wgpuBufferRelease(rb);
    try rig.deinit();
}

test "a mapped-at-creation buffer cannot be written until it is unmapped" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const b = rig.mappedBuffer(copy_dst, 16);
    rig.write(b, 0, "abcd");
    try t.expectEqualStrings("In wgpuQueueWriteBuffer: the buffer is mapped or has a map pending", rig.lastError());
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

test "zero-initialised host memory that is not coherent is flushed, and so reads zeros after an invalidate" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{noncoherent()} });
    const rb = rig.buffer(map_read | copy_dst, 100);
    try t.expectEqual(@as(u32, 1), fake.seen.flushes);
    try t.expectEqual(@as(u64, 128), fake.seen.last_flush_size); // 100 bytes rounded out to the 64 byte atom
    const lb = rig.buffer(copy_src | copy_dst, 100); // device-local type, host-visible, not coherent
    try t.expectEqual(@as(u32, 2), fake.seen.flushes);
    port.wgpuBufferRelease(rb);
    port.wgpuBufferRelease(lb);
    try rig.deinit();
}

test "buffers in non-coherent memory start on an atom and fill whole atoms, so syncing one never reaches a neighbour" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{noncoherent()} });
    const first = rig.buffer(map_read | copy_dst, 8);
    try t.expectEqual(@as(u64, 0), fake.seen.last_bind_offset);
    const second = rig.buffer(map_read | copy_dst, 8);
    try t.expectEqual(@as(u64, 64), fake.seen.last_bind_offset);
    var rec: MapRecord = .{};
    rig.map(second, c.WGPUMapMode_Read, 0, 8, &rec, process);
    rig.pump();
    try t.expectEqual(@as(u64, 64), fake.seen.last_flush_offset);
    try t.expectEqual(@as(u64, 64), fake.seen.last_flush_size);
    port.wgpuBufferUnmap(second);
    port.wgpuBufferRelease(first);
    port.wgpuBufferRelease(second);
    try rig.deinit();
    // coherent memory keeps the driver's own alignment
    try rig.init(.{});
    const x = rig.buffer(copy_dst, 8);
    const y = rig.buffer(copy_dst, 8);
    try t.expectEqual(@as(u64, 16), fake.seen.last_bind_offset);
    port.wgpuBufferRelease(x);
    port.wgpuBufferRelease(y);
    try rig.deinit();
}

test "a copy between buffers of two devices is an encoder error" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    var second: dt.DeviceResult = .{};
    const desc = second.descriptor(null);
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, second.info(process));
    rig.pump();
    const other = second.devicePtr();
    const d: c.WGPUBufferDescriptor = .{ .usage = copy_src | copy_dst, .size = 16 };
    const foreign = port.wgpuDeviceCreateBuffer(object.handleOf(c.WGPUDevice, other), &d);
    const mine = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, mine, 0, foreign, 0, 4);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the buffers belong to another device than the encoder", rig.lastError());
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferRelease(foreign);
    port.wgpuBufferRelease(mine);
    other.releasePublic();
    try rig.deinit();
}

test "after the last public release, a zero-fill still pending is flushed and a late unmap or map changes nothing" {
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{discrete()} });
    const local = rig.buffer(copy_dst, 16); // zero-filled through pending writes
    const m = rig.mappedBuffer(copy_dst, 16);
    port.wgpuQueueRelease(rig.queue);
    port.wgpuDeviceRelease(rig.dev);
    port.wgpuBufferUnmap(m);
    try t.expectEqual(@as(usize, 0), rig.device.pending.refs.items.len);
    try t.expectEqual(@as(u32, 1), gpu.log.fills);
    port.wgpuBufferRelease(local);
    port.wgpuBufferRelease(m);
    port.wgpuAdapterRelease(rig.adapter);
    port.wgpuInstanceRelease(object.handleOf(c.WGPUInstance, rig.inst));
    try expectNothingLive();
}

test "a submit that cannot get memory for its record reports out of memory and submits nothing, and can be retried" {
    var failing: FailOnce = .{ .backing = t.allocator, .fail_at = std.math.maxInt(usize) };
    var rig: Rig = undefined;
    try rig.initOn(.{}, failing.allocator(), false);
    const a = rig.buffer(copy_src | copy_dst, 16);
    const b = rig.buffer(copy_src | copy_dst, 16);
    const enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, b, 0, 16);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    failing.fail_at = failing.index; // the submission record is the first allocation of the submit
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expect(failing.failed);
    try t.expectEqualStrings("In wgpuQueueSubmit: out of memory", rig.lastError());
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    try rig.deinit();
}

// ---------------------------------------------------------------- failure sweeps

/// Everything the slice does, once; every call may fail and nothing may leak or crash.
pub fn scenario(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    config.devices = &.{discrete()};
    fake.reset(config);
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(null, ar.info(process));
    inst.processEvents();
    if (ar.status != c.WGPURequestAdapterStatus_Success) return;
    const adapter = ar.adapterPtr();
    defer object.release(adapter);
    var dr: dt.DeviceResult = .{};
    const desc = dr.descriptor(process);
    _ = adapter.requestDevice(&desc, dr.info(process));
    inst.processEvents();
    if (dr.status != c.WGPURequestDeviceStatus_Success) return;
    const device = dr.devicePtr();
    defer device.releasePublic();
    const dev = object.handleOf(c.WGPUDevice, device);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);

    const d1: c.WGPUBufferDescriptor = .{ .usage = copy_src | copy_dst, .size = 64 };
    const d2: c.WGPUBufferDescriptor = .{ .usage = map_read | copy_dst, .size = 64 };
    const d3: c.WGPUBufferDescriptor = .{ .usage = copy_src | copy_dst, .size = 32, .mappedAtCreation = 1 };
    const a = port.wgpuDeviceCreateBuffer(dev, &d1) orelse return;
    defer port.wgpuBufferRelease(a);
    const rb = port.wgpuDeviceCreateBuffer(dev, &d2) orelse return;
    defer port.wgpuBufferRelease(rb);
    const m = port.wgpuDeviceCreateBuffer(dev, &d3) orelse return;
    defer port.wgpuBufferRelease(m);
    if (port.wgpuBufferGetMappedRange(m, 0, 32)) |p| @memset(@as([*]u8, @ptrCast(p))[0..32], 7);
    port.wgpuBufferUnmap(m);
    port.wgpuQueueWriteBuffer(queue, a, 0, "0123456789abcdef", 16);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    defer port.wgpuCommandEncoderRelease(enc);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, a, 0, rb, 0, 16);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, m, 0, rb, 16, 32);
    if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
        defer port.wgpuCommandBufferRelease(cb);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
    var rec: MapRecord = .{};
    _ = port.wgpuBufferMapAsync(rb, c.WGPUMapMode_Read, 0, 64, rec.info(process));
    _ = port.wgpuDevicePoll(dev, 1, null);
    inst.processEvents();
    if (rec.status == c.WGPUMapAsyncStatus_Success) {
        _ = port.wgpuBufferGetConstMappedRange(rb, 0, 64);
        port.wgpuBufferUnmap(rb);
    }
    port.wgpuBufferDestroy(a);
}

test "a Vulkan failure at any call ends cleanly and leaks nothing, whatever the call returns" {
    for ([_]vc.VkResult{ vc.VK_ERROR_OUT_OF_DEVICE_MEMORY, vc.VK_ERROR_DEVICE_LOST }) |result| {
        var k: u32 = 0;
        while (true) : (k += 1) {
            try scenario(std.heap.page_allocator, .{ .fail_at = k, .fail_result = result });
            try expectNothingLive();
            if (!fake.seen.failed_a_call) break;
            try t.expect(k < 200);
        }
        try t.expect(k > 20);
    }
}

/// An allocator that fails its `fail_at`th allocation and no other, so every later step runs after the failure.
pub const FailOnce = struct {
    backing: std.mem.Allocator,
    fail_at: usize,
    index: usize = 0,
    failed: bool = false,

    pub fn allocator(self: *FailOnce) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        defer self.index += 1;
        if (self.index == self.fail_at) {
            self.failed = true;
            return null;
        }
        return self.backing.rawAlloc(len, alignment, ra);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        return self.backing.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        return self.backing.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *FailOnce = @ptrCast(@alignCast(ctx));
        self.backing.rawFree(memory, alignment, ra);
    }
};

test "a host allocation failure at any point ends cleanly and leaks nothing" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: FailOnce = .{ .backing = t.allocator, .fail_at = k };
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 600);
    }
    try t.expect(k > 30);
}

test "once the host is out of memory for good, the stack still ends cleanly" {
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = k });
        scenario(failing.allocator(), .{}) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try expectNothingLive();
        if (!failing.has_induced_failure) break;
        try t.expect(k < 600);
    }
    try t.expect(k > 8);
}
