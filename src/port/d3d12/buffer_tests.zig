//! Buffers and buffer copies on the D3D12 backend, through the exported `wgpu*` functions: memory from heaps through the
//! sub-allocator, mapping, `writeBuffer`, copies between buffers, zero-initialisation and retirement. The scenarios that move bytes
//! run on `fake_d3d12.zig` and, on Windows, on the system's D3D12 on the GPU and on WARP with the debug layer on; the fake also
//! checks the heaps, the states each copy needs (and that D3D12 returns a buffer to `COMMON` after each `ExecuteCommandLists`),
//! and that nothing still in use is released. The core's buffer rules are the core's, tested once (`buffer_tests.zig`).
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const dt = @import("../vulkan/driver_tests.zig");
const bt = @import("../vulkan/buffer_tests.zig");
const fake = @import("fake_d3d12.zig");
const d3d_buffer = @import("buffer.zig");

const t = std.testing;
const dc = d3d.c;
const eq = dt.eq;
const spontaneous = c.WGPUCallbackMode_AllowSpontaneous;
const process = c.WGPUCallbackMode_AllowProcessEvents;

const map_read = c.WGPUBufferUsage_MapRead;
const map_write = c.WGPUBufferUsage_MapWrite;
const copy_src = c.WGPUBufferUsage_CopySrc;
const copy_dst = c.WGPUBufferUsage_CopyDst;

pub const d3d12_only: c.WGPURequestAdapterOptions = .{ .backendType = c.WGPUBackendType_D3D12 };
pub const warp_only: c.WGPURequestAdapterOptions = .{ .backendType = c.WGPUBackendType_D3D12, .forceFallbackAdapter = 1 };

/// An instance, a D3D12 device and its queue.
pub const Rig = struct {
    inst: *instance_mod.Instance,
    adapter: c.WGPUAdapter,
    result: dt.DeviceResult,
    dev: c.WGPUDevice,
    queue: c.WGPUQueue,

    /// On the fake, configured with `cfg`.
    pub fn init(self: *Rig, cfg: fake.Config) !void {
        var conf = cfg;
        if (conf.adapters.len == 0) conf.adapters = &.{.{ .name = "Arc" }};
        fake.reset(conf);
        try self.initOn(try instance_mod.Instance.create(std.heap.page_allocator, true, fake.source(), .{}), d3d12_only);
    }

    /// On `inst` (whose reference it takes), the adapter `options` selects.
    pub fn initOn(self: *Rig, inst: *instance_mod.Instance, options: c.WGPURequestAdapterOptions) !void {
        try self.initChained(inst, options, null);
    }

    /// As `initOn`, with `chain` as the device descriptor's `nextInChain`.
    pub fn initChained(self: *Rig, inst: *instance_mod.Instance, options: c.WGPURequestAdapterOptions, chain: ?*const c.WGPUChainedStruct) !void {
        self.inst = inst;
        errdefer inst.releasePublic();
        var ar: dt.AdapterResult = .{};
        _ = inst.requestAdapter(&options, ar.info(spontaneous));
        try eq(c.WGPURequestAdapterStatus_Success, ar.status);
        self.adapter = ar.adapter;
        errdefer port.wgpuAdapterRelease(self.adapter);
        self.result = .{};
        var desc = self.result.descriptor(spontaneous);
        // With immediates and binding arrays, which every D3D12 adapter has, for the suites that use them.
        const Feature = @import("../adapter.zig").Feature;
        const features = [_]c.WGPUFeatureName{ @backingInt(Feature.immediates), @backingInt(Feature.binding_arrays) };
        desc.requiredFeatureCount = features.len;
        desc.requiredFeatures = &features;
        desc.nextInChain = @constCast(chain);
        _ = ar.adapterPtr().requestDevice(&desc, self.result.info(spontaneous));
        try eq(c.WGPURequestDeviceStatus_Success, self.result.status);
        self.dev = self.result.device;
        self.queue = port.wgpuDeviceGetQueue(self.dev);
    }

    pub fn deinit(self: *Rig) void {
        port.wgpuQueueRelease(self.queue);
        port.wgpuDeviceRelease(self.dev);
        port.wgpuAdapterRelease(self.adapter);
        self.inst.releasePublic();
    }

    pub fn buffer(self: *Rig, usage: u64, size: u64) c.WGPUBuffer {
        const d: c.WGPUBufferDescriptor = .{ .usage = usage, .size = size };
        return port.wgpuDeviceCreateBuffer(self.dev, &d);
    }

    /// A buffer mapped at creation, filled with `data`, then unmapped.
    pub fn filled(self: *Rig, usage: u64, data: []const u8) c.WGPUBuffer {
        const d: c.WGPUBufferDescriptor = .{ .usage = usage, .size = data.len, .mappedAtCreation = 1 };
        const b = port.wgpuDeviceCreateBuffer(self.dev, &d);
        const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(b, 0, data.len).?);
        @memcpy(p[0..data.len], data);
        port.wgpuBufferUnmap(b);
        return b;
    }

    /// Records the copies of `copies` in one command buffer and submits it.
    fn copies(self: *Rig, list: []const Copy) void {
        const enc = port.wgpuDeviceCreateCommandEncoder(self.dev, null);
        for (list) |cp| port.wgpuCommandEncoderCopyBufferToBuffer(enc, cp.src, cp.src_offset, cp.dst, cp.dst_offset, cp.size);
        const cb = port.wgpuCommandEncoderFinish(enc, null);
        port.wgpuCommandEncoderRelease(enc);
        port.wgpuQueueSubmit(self.queue, 1, &[_]c.WGPUCommandBuffer{cb});
        port.wgpuCommandBufferRelease(cb);
    }

    const Copy = struct { src: c.WGPUBuffer, src_offset: u64 = 0, dst: c.WGPUBuffer, dst_offset: u64 = 0, size: u64 };

    /// The `len` bytes at `offset` of `b` (a `MAP_READ` buffer), mapped for reading once the GPU is done; the caller unmaps.
    pub fn read(self: *Rig, b: c.WGPUBuffer, offset: usize, len: usize) ![]const u8 {
        var rec: bt.MapRecord = .{};
        _ = port.wgpuBufferMapAsync(b, c.WGPUMapMode_Read, offset, len, rec.info(process));
        _ = port.wgpuDevicePoll(self.dev, 1, null);
        port.wgpuInstanceProcessEvents(object.handleOf(c.WGPUInstance, self.inst));
        try t.expectEqual(@as(u32, 1), rec.calls);
        try eq(c.WGPUMapAsyncStatus_Success, rec.status);
        const p: [*]const u8 = @ptrCast(port.wgpuBufferGetConstMappedRange(b, offset, len).?);
        return p[0..len];
    }

    /// Copies `len` bytes of `b` into a new readback buffer and checks them against `want`.
    pub fn expectContents(self: *Rig, b: c.WGPUBuffer, want: []const u8) !void {
        const rb = self.buffer(map_read | copy_dst, want.len);
        defer port.wgpuBufferRelease(rb);
        self.copies(&.{.{ .src = b, .dst = rb, .size = want.len }});
        try t.expectEqualSlices(u8, want, try self.read(rb, 0, want.len));
        port.wgpuBufferUnmap(rb);
    }
};

pub fn pattern(comptime n: usize, seed: u8) [n]u8 {
    var out: [n]u8 = undefined;
    for (&out, 0..) |*b, i| b.* = @truncate(i *% 7 +% seed);
    return out;
}

// ---------------------------------------------------------------- scenarios on every device

/// Bytes written through a mapping reach the GPU, go through a buffer of its own, and come back through a readback mapping.
fn roundTrip(rig: *Rig) !void {
    const data = pattern(4096, 3);
    const up = rig.filled(map_write | copy_src, &data);
    defer port.wgpuBufferRelease(up);
    const mid = rig.buffer(copy_src | copy_dst, data.len);
    defer port.wgpuBufferRelease(mid);
    rig.copies(&.{.{ .src = up, .dst = mid, .size = data.len }});
    try rig.expectContents(mid, &data);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// `writeBuffer` stages its bytes and the next submission copies them first; writes land where they were put.
fn writeBuffer(rig: *Rig) !void {
    const b = rig.buffer(copy_src | copy_dst, 1024);
    defer port.wgpuBufferRelease(b);
    const data = pattern(256, 9);
    port.wgpuQueueWriteBuffer(rig.queue, b, 512, &data, data.len);
    port.wgpuQueueWriteBuffer(rig.queue, b, 0, &data, 16);
    var want: [1024]u8 = @splat(0);
    @memcpy(want[512..768], &data);
    @memcpy(want[0..16], data[0..16]);
    try rig.expectContents(b, &want);
}

/// A buffer nobody wrote reads zeros: one of the GPU's own (cleared by a copy), a readback one (cleared by the CPU), and one
/// mapped at creation without being mappable (through staging).
fn zeroInit(rig: *Rig) !void {
    const zeros: [3000]u8 = @splat(0);
    const own = rig.buffer(copy_src | c.WGPUBufferUsage_Storage, zeros.len);
    defer port.wgpuBufferRelease(own);
    try rig.expectContents(own, &zeros);
    const rb = rig.buffer(map_read | copy_dst, zeros.len);
    defer port.wgpuBufferRelease(rb);
    try t.expectEqualSlices(u8, &zeros, try rig.read(rb, 0, zeros.len));
    port.wgpuBufferUnmap(rb);
    const data = pattern(64, 1);
    const staged = rig.filled(copy_src | c.WGPUBufferUsage_Vertex, &data);
    defer port.wgpuBufferRelease(staged);
    try rig.expectContents(staged, &data);
}

/// Copies that write a buffer and read it again in one command buffer, and across submissions, each see the last write.
fn chains(rig: *Rig) !void {
    const data = pattern(512, 5);
    const src = rig.filled(map_write | copy_src, &data);
    defer port.wgpuBufferRelease(src);
    const a = rig.buffer(copy_src | copy_dst, 512);
    defer port.wgpuBufferRelease(a);
    const b = rig.buffer(copy_src | copy_dst, 512);
    defer port.wgpuBufferRelease(b);
    rig.copies(&.{
        .{ .src = src, .dst = a, .size = 512 },
        .{ .src = a, .dst = b, .size = 256 }, // a written then read in one list
        .{ .src = a, .src_offset = 256, .dst = b, .dst_offset = 256, .size = 256 }, // a read again
        .{ .src = src, .dst = a, .size = 128 }, // a written after its reads
    });
    rig.copies(&.{.{ .src = b, .dst = a, .dst_offset = 128, .size = 128 }}); // the next submission: both start over
    var want = data;
    @memcpy(want[128..256], data[0..128]);
    try rig.expectContents(a, &want);
    try rig.expectContents(b, &data);
}

/// A buffer of 8 MiB or more gets a heap of its own, and many small ones share heaps.
fn sizes(rig: *Rig) !void {
    const big = rig.buffer(copy_src | copy_dst, 9 << 20);
    defer port.wgpuBufferRelease(big);
    var small: [20]c.WGPUBuffer = undefined;
    for (&small) |*s| s.* = rig.buffer(copy_src | copy_dst, 100);
    defer for (small) |s| port.wgpuBufferRelease(s);
    const data = pattern(100, 2);
    port.wgpuQueueWriteBuffer(rig.queue, small[19], 0, &data, data.len);
    port.wgpuQueueWriteBuffer(rig.queue, big, (9 << 20) - 100, &data, data.len);
    rig.copies(&.{.{ .src = big, .src_offset = (9 << 20) - 100, .dst = small[0], .size = 100 }});
    try rig.expectContents(small[19], &data);
    try rig.expectContents(small[0], &data);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

const scenarios = .{ roundTrip, writeBuffer, zeroInit, chains, sizes };

test "buffers move bytes on the fake: mapping, writeBuffer, zero-init, copy chains and sizes" {
    inline for (scenarios) |s| {
        var rig: Rig = undefined;
        try rig.init(.{});
        try s(&rig);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "buffers move bytes on the system's D3D12, on the GPU and on WARP (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ d3d12_only, warp_only }) |options| {
        inline for (scenarios) |s| {
            var rig: Rig = undefined;
            try rig.initOn(try instance_mod.createSystem(), options);
            defer rig.deinit();
            try s(&rig);
        }
    }
}

// ---------------------------------------------------------------- what the fake sees

test "each class of buffer is a placed resource in a heap of its type, in the state the heap pins, and the CPU's ones are mapped" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const dev = &rig.result.devicePtr().hal.d3d12;
    const Case = struct { usage: u64, kind: d3d_buffer.MemoryType };
    for ([_]Case{
        .{ .usage = copy_dst | c.WGPUBufferUsage_Storage, .kind = .default },
        .{ .usage = map_write | copy_src, .kind = .upload },
        .{ .usage = map_read | copy_dst, .kind = .readback },
    }) |cs| {
        const b = rig.buffer(cs.usage, 100);
        const half = &object.cast(@import("../buffer.zig").Buffer, b, "test").hal.?.d3d12;
        try t.expectEqual(cs.kind != .default, half.mapped() != null);
        try t.expect(half.coherent());
        try t.expectEqual(@as(u64, 0), half.allocation.offset % d3d_buffer.placement);
        try t.expectEqual(@as(usize, 1), dev.memory.blockCount(@backingInt(cs.kind), @backingInt(d3d_buffer.Category.buffer)));
        port.wgpuBufferRelease(b);
    }
    rig.deinit();
    try fake.expectNothingLive();
}

test "a copy in a fresh command list starts from COMMON, and a buffer written and read in one list moves between the two states" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const data = pattern(64, 4);
    const src = rig.filled(map_write | copy_src, &data);
    const a = rig.buffer(copy_src | copy_dst, 64);
    const b = rig.buffer(copy_src | copy_dst, 64);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    const before = fake.seen.transitions;
    rig.copies(&.{ .{ .src = src, .dst = a, .size = 64 }, .{ .src = a, .dst = b, .size = 64 } });
    // the zero-fills of a and b went in the submission before; here a goes COMMON -> COPY_DEST -> COPY_SOURCE, b COMMON -> COPY_DEST
    try t.expectEqual(before + 3, fake.seen.transitions);
    rig.copies(&.{.{ .src = a, .dst = b, .size = 64 }}); // read again, a list later: from COMMON again
    try t.expectEqual(before + 5, fake.seen.transitions);
    for ([_]c.WGPUBuffer{ src, a, b }) |x| port.wgpuBufferRelease(x);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a buffer released while the GPU uses it is freed once that submission retires" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const a = rig.buffer(copy_src | copy_dst, 64);
    const b = rig.buffer(copy_src | copy_dst, 64);
    rig.copies(&.{.{ .src = a, .dst = b, .size = 64 }});
    port.wgpuBufferRelease(a);
    port.wgpuBufferRelease(b);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 3), fake.seen.live_resources); // the zero buffer and both, still in flight
    fake.setCompleted(fake.seen.last_signal); // the GPU finishes
    _ = port.wgpuDevicePoll(rig.dev, 0, null); // retires, frees
    try t.expectEqual(@as(i32, 1), fake.seen.live_resources);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a heap that cannot be made, a resource that cannot be placed or a buffer that cannot be mapped makes an invalid buffer" {
    // The device maps its zeroed buffer once when it is made.
    for ([_][]const u8{ "CreateHeap", "CreatePlacedResource", "Map" }, [_]u32{ 0, 0, 1 }) |method, after| {
        var rig: Rig = undefined;
        try rig.init(.{ .fail_method = method, .fail_after = after });
        const b = rig.buffer(map_read | copy_dst, 64);
        try t.expectEqual(@as(usize, 1), rig.result.errors);
        try t.expect(std.mem.startsWith(u8, rig.result.error_text[0..rig.result.error_len], "In wgpuDeviceCreateBuffer: cannot create a buffer of 64 bytes"));
        port.wgpuBufferRelease(b);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "the allocate_memory and create_object faults fail a buffer's heap and its resource" {
    fault.reset();
    defer fault.reset();
    for ([_]fault.DriverFault{ .allocate_memory, .create_object }) |f| {
        var rig: Rig = undefined;
        try rig.init(.{});
        fault.failDriver(f, 0);
        const b = rig.buffer(copy_dst, 64);
        try t.expect(fault.driverInjected());
        try t.expectEqualStrings("In wgpuDeviceCreateBuffer: cannot create a buffer of 64 bytes: OutOfDeviceMemory", rig.result.error_text[0..rig.result.error_len]);
        port.wgpuBufferRelease(b);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "an empty heap is freed unless it is the last of its pool, and a dedicated one with its buffer" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // Four buffers of 7 MiB fill a block of 32 MiB, a fifth takes a second; 9 MiB is a heap of its own.
    var bufs: [5]c.WGPUBuffer = undefined;
    for (&bufs) |*b| b.* = rig.buffer(copy_dst, 7 << 20);
    try t.expectEqual(@as(i32, 2), fake.seen.live_heaps);
    const big = rig.buffer(copy_dst, 9 << 20);
    try t.expectEqual(@as(i32, 3), fake.seen.live_heaps);
    port.wgpuBufferRelease(big);
    port.wgpuBufferRelease(bufs[4]);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqual(@as(i32, 1), fake.seen.live_heaps);
    for (bufs[0..4]) |b| port.wgpuBufferRelease(b);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqual(@as(i32, 1), fake.seen.live_heaps); // the last of its pool stays
    rig.deinit();
    try fake.expectNothingLive();
}
