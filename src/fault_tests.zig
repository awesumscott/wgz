//! Tests of the GPU creation fault seam and of the wgz cleanup it reaches, and (port builds only) of the faults the Zig port raises
//! inside itself: failed Vulkan calls, a hung submission, failed host allocations.
const std = @import("std");
const builtin = @import("builtin");
const gpu = @import("gpu.zig");
const GpuTimer = @import("gpu_timer.zig").GpuTimer;
const timing_check = @import("timing_check.zig");
const occlusion_check = @import("occlusion_check.zig");
const Headless = @import("headless.zig");
const sync = @import("wgz_input").sync;
const wgz_shaders = @import("wgz_shaders");
const fault = gpu.fault;
const t = std.testing;

fn inst() !gpu.Instance {
    return gpu.Instance.init();
}

test "fault: disarmed it only counts creations and fails nothing" {
    fault.reset();
    defer fault.reset();
    const i = try inst();
    defer i.deinit();
    try t.expectEqual(@as(u64, 1), fault.created());
    try t.expect(!fault.injected());
}

test "fault: failNextOf(kind) fails the next creation of that kind alone, once, and reset disarms it" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    fault.reset();
    fault.failNextOf(.texture);
    const buf = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    defer buf.deinit();
    try t.expect(!fault.injected());
    const desc: gpu.TextureDescriptor = .{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .copy_dst = true } };
    try t.expectError(error.CreateFailed, h.device.createTexture(desc));
    try t.expect(fault.injected());
    try t.expectEqual(fault.Kind.texture, fault.injectedKind());
    const after = try h.device.createTexture(desc);
    after.deinit();
    try t.expectEqual(@as(u64, 2), fault.createdOf(.texture));
    try t.expectEqual(@as(u64, 1), fault.createdOf(.buffer));
    fault.reset();
    try t.expectEqual(@as(u64, 0), fault.createdOf(.texture));
    fault.failNextOf(.texture);
    fault.reset();
    const disarmed = try h.device.createTexture(desc);
    disarmed.deinit();
    try t.expect(!fault.injected());
}

test "fault: failAfter(k) fails exactly the creation after k others, once, and reset disarms it" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    fault.reset();
    fault.failAfter(1);
    const first = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    defer first.deinit();
    try t.expect(!fault.injected());
    try t.expectError(error.CreateFailed, h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } }));
    try t.expect(fault.injected());
    try t.expectEqual(fault.Kind.buffer, fault.injectedKind());
    const after = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    after.deinit();
    try t.expectEqual(@as(u64, 3), fault.created());
    fault.reset();
    try t.expect(!fault.injected());
    try t.expectEqual(@as(u64, 0), fault.created());
}

/// One of every creation the thin API wraps, in a fixed order; releases whatever it made. The first failure propagates.
fn createEverything(h: *Headless) !void {
    const d = h.device;
    const buf = try d.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    defer buf.deinit();
    const tex = try d.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .texture_binding = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const smp = try d.createSampler(.{});
    defer smp.deinit();
    const sm = try d.createShaderModule(.{ .code = wgz_shaders.tiny });
    defer sm.deinit();
    const bgl = try d.createBindGroupLayout(.{ .entries = &.{.{ .binding = 0, .visibility = .{ .vertex = true }, .buffer = .{ .type = .uniform } }} });
    defer bgl.deinit();
    const ubuf = try d.createBuffer(.{ .size = 16, .usage = .{ .uniform = true } });
    defer ubuf.deinit();
    const bg = try d.createBindGroup(.{ .layout = bgl, .entries = &.{.{ .binding = 0, .buffer = ubuf.handle, .size = 16 }} });
    defer bg.deinit();
    const pl = try d.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
    defer pl.deinit();
    const rp = try d.createRenderPipeline(.{ .layout = pl, .vertex = .{ .module = sm, .entry_point = "vs" }, .fragment = .{ .module = sm, .entry_point = "fs", .targets = &.{.{ .format = .rgba8_unorm }} } });
    defer rp.deinit();
    const cp = try d.createComputePipeline(.{ .module = sm, .entry_point = "cs" });
    defer cp.deinit();
    const enc = try d.createCommandEncoder(null);
    defer enc.deinit();
    const cpass = try enc.beginComputePass(.{});
    cpass.end();
    cpass.deinit();
    const rpass = try enc.beginRenderPass(.{ .color_attachments = &.{.{ .view = view.handle, .load_op = .clear, .store_op = .store }} });
    rpass.end();
    rpass.deinit();
    const cb = try enc.finish();
    cb.deinit();
}

test "fault: every wrapper reports CreateFailed when its creation is the one that fails, and the next run succeeds" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    fault.reset();
    try createEverything(&h);
    const total = fault.created();
    try t.expectEqual(@as(u64, 15), total);
    var seen: [@typeInfo(fault.Kind).@"enum".field_names.len]bool = @splat(false);
    const live = fault.live();
    for (0..total) |k| {
        fault.reset();
        fault.failAfter(k);
        try t.expectError(error.CreateFailed, createEverything(&h));
        try t.expect(fault.injected());
        try t.expectEqual(live, fault.live());
        seen[@backingInt(fault.injectedKind())] = true;
        fault.reset();
        try createEverything(&h);
        try t.expectEqual(live, fault.live());
    }
    // Every kind but the ones made elsewhere (threads, instance/adapter/device by Headless, query sets by GpuTimer, surface acquires by a window surface) failed once.
    for (seen, 0..) |s, i| {
        const kind: fault.Kind = @fromBackingInt(@intCast(i));
        const elsewhere = kind == .thread or kind == .instance or kind == .adapter or kind == .device or kind == .query_set or kind == .surface_acquire;
        try t.expectEqual(!elsewhere, s);
    }
    try t.expectEqual(@as(usize, 0), h.error_count);
}

test "fault: a Headless.init that loses its instance, adapter or device returns the error and releases what it made" {
    fault.reset();
    defer fault.reset();
    const live = fault.live();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failAfter(k);
        var h: Headless = undefined;
        if (h.init(.{})) |_| {
            h.deinit();
            // Only the software adapter request may recover (it retries without the fallback flag).
            if (fault.injected()) try t.expectEqual(fault.Kind.adapter, fault.injectedKind());
        } else |e| {
            try t.expect(fault.injected());
            try t.expect(e == error.CreateFailed or e == error.NoAdapter or e == error.NoDevice);
        }
        try t.expectEqual(live, fault.live());
        if (!fault.injected()) break;
        try t.expect(k < 8);
    }
    try t.expect(k >= 3); // instance, adapter and device were each reached
    fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    h.deinit();
}

test "fault: Headless readback helpers fail cleanly at each creation and still read afterwards" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const src = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_src = true, .copy_dst = true } });
    defer src.deinit();
    h.queue.writeBuffer(src, 0, &[_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 });
    const tex = try h.device.createTexture(.{ .size = .{ .width = 2, .height = 2 }, .format = .rgba8_unorm, .usage = .{ .copy_src = true, .copy_dst = true } });
    defer tex.deinit();
    h.queue.writeTexture(.{ .texture = tex }, &@as([16]u8, std.simd.repeat(16, [_]u8{ 9, 8, 7, 6 })), .{ .bytes_per_row = 8, .rows_per_image = 2 }, .{ .width = 2, .height = 2 });
    const live = fault.live();
    for (0..3) |k| {
        fault.reset();
        fault.failAfter(k);
        try t.expectError(error.CreateFailed, h.readBuffer(t.allocator, src, 16));
        try t.expect(fault.injected());
        fault.reset();
        fault.failAfter(k);
        try t.expectError(error.CreateFailed, h.readTexture(t.allocator, tex));
        try t.expect(fault.injected());
        try t.expectEqual(live, fault.live());
    }
    fault.reset();
    const b = try h.readBuffer(t.allocator, src, 16);
    defer t.allocator.free(b);
    try t.expectEqual(@as(u8, 16), b[15]);
    const px = try h.readTexture(t.allocator, tex);
    defer t.allocator.free(px);
    try t.expectEqual(@as(u8, 9), px[0]);
    try t.expectEqual(@as(usize, 0), h.error_count);
}

test "fault: GpuTimer.init fails at every creation without keeping anything, and then succeeds" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    const live = fault.live();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failAfter(k);
        var timer: GpuTimer = undefined;
        if (timer.init(h.device, h.queue)) |ok| {
            try t.expect(ok);
            timer.deinit();
            try t.expectEqual(live, fault.live());
            break;
        } else |e| {
            try t.expectEqual(error.CreateFailed, e);
            try t.expect(fault.injected());
            try t.expectEqual(live, fault.live());
        }
    }
    try t.expectEqual(@as(u64, GpuTimer.frames_in_flight * 3), k); // a query set and two buffers for every ring slot
    fault.reset();
    var timer: GpuTimer = undefined;
    try t.expect(try timer.init(h.device, h.queue));
    timer.deinit();
    try t.expectEqual(@as(usize, 0), h.error_count);
}

test "fault: the timing check's start fails at every creation without keeping anything, and then runs" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    const live = fault.live();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failAfter(k);
        var run: timing_check.ComputeTiming = undefined;
        if (run.start(h.device, h.queue, null)) |_| {
            try t.expect(!fault.injected());
            var polls: u32 = 0;
            while (run.result() == null and polls < 100) : (polls += 1) _ = h.device.poll(true);
            try t.expect(run.result() != null);
            run.deinit();
            try t.expectEqual(live, fault.live());
            break;
        } else |e| {
            try t.expectEqual(error.CreateFailed, e);
            try t.expect(fault.injected());
            try t.expectEqual(live, fault.live());
        }
    }
    try t.expectEqual(@as(u64, 12), k);
    try t.expectEqual(@as(usize, 0), h.error_count);
}

test "fault: the occlusion check's start fails at every creation without keeping anything, and then runs" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const live = fault.live();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failAfter(k);
        var run: occlusion_check.OcclusionCheck = undefined;
        if (run.start(h.device, h.queue, null)) |_| {
            try t.expect(!fault.injected());
            var polls: u32 = 0;
            while (run.result() == null and polls < 100) : (polls += 1) _ = h.device.poll(true);
            try t.expect(run.result() != null);
            run.deinit();
            try t.expectEqual(live, fault.live());
            break;
        } else |e| {
            try t.expectEqual(error.CreateFailed, e);
            try t.expect(fault.injected());
            try t.expectEqual(live, fault.live());
        }
    }
    try t.expectEqual(@as(u64, 12), k);
    try t.expectEqual(@as(usize, 0), h.error_count);
}

test "fault: a blocking adapter or device request whose callback never fires times out" {
    fault.reset();
    defer fault.reset();
    const i = try inst();
    defer i.deinit();
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, Headless.requestAdapter(i));
    fault.reset();
    const a = try Headless.requestAdapter(i);
    defer a.deinit();
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, a.requestDevice(i, .{}));
    fault.reset();
    const d = try a.requestDevice(i, .{});
    d.deinit();
}

test "fault: a blocking map whose callback never fires times out and the buffer maps once it fires" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const b = try h.device.createBuffer(.{ .size = 16, .usage = .{ .map_read = true, .copy_dst = true } });
    defer b.deinit();
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, b.mapBlocking(h.device, .{ .read = true }, 0, 16));
    b.unmap();
    fault.reset();
    try b.mapBlocking(h.device, .{ .read = true }, 0, 16);
    b.unmap();
}

fn noop() void {}

test "fault: spawn fails with SystemResources when armed and otherwise starts the thread" {
    fault.reset();
    defer fault.reset();
    fault.failAfter(1);
    const first = try fault.spawn(.{}, noop, .{});
    first.join();
    try t.expectError(error.SystemResources, fault.spawn(.{}, noop, .{}));
    try t.expectEqual(fault.Kind.thread, fault.injectedKind());
    const after = try fault.spawn(.{}, noop, .{});
    after.join();
}

const canary_len = 16 * 1024;

/// Fills a large stack array with a pattern so it covers the frames a returned helper used, runs `fire` (which completes or aborts the pending request) and reports whether any byte changed.
noinline fn stackSurvivesLateCallback(ctx: anytype, comptime fire: fn (@TypeOf(ctx)) void) bool {
    var canary: [canary_len]u8 = undefined;
    @memset(&canary, 0xAB);
    std.mem.doNotOptimizeAway(&canary);
    fire(ctx);
    std.mem.doNotOptimizeAway(&canary);
    for (canary) |b| if (b != 0xAB) return false;
    return true;
}

fn timedOutMap(b: gpu.Buffer, d: gpu.Device) !void {
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, b.mapBlocking(d, .{ .read = true }, 0, 16));
}

test "fault: a timed-out blocking map does not write into the dead frame when it completes or aborts later" {
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const Fire = struct {
        fn complete(d: gpu.Device) void {
            _ = d.poll(true);
        }
        fn abort(b: gpu.Buffer) void {
            b.unmap();
        }
    };
    const b = try h.device.createBuffer(.{ .size = 16, .usage = .{ .map_read = true, .copy_dst = true } });
    defer b.deinit();
    try timedOutMap(b, h.device);
    try t.expect(stackSurvivesLateCallback(h.device, Fire.complete));
    b.unmap();
    fault.reset();
    try timedOutMap(b, h.device);
    try t.expect(stackSurvivesLateCallback(b, Fire.abort));
    _ = h.device.poll(true);
    fault.reset();
    try b.mapBlocking(h.device, .{ .read = true }, 0, 16);
    b.unmap();
}

fn timedOutAdapter(i: gpu.Instance) !void {
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, i.requestAdapter(.{ .force_fallback_adapter = true }));
}

fn timedOutDevice(a: gpu.Adapter, i: gpu.Instance) !void {
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, a.requestDevice(i, .{}));
}

test "fault: a timed-out adapter or device request does not write into the dead frame when it completes later" {
    fault.reset();
    defer fault.reset();
    const i = try inst();
    defer i.deinit();
    const Fire = struct {
        fn pump(inst_: gpu.Instance) void {
            inst_.processEvents();
        }
    };
    try timedOutAdapter(i);
    try t.expect(stackSurvivesLateCallback(i, Fire.pump));
    fault.reset();
    const a = try Headless.requestAdapter(i);
    defer a.deinit();
    try timedOutDevice(a, i);
    try t.expect(stackSurvivesLateCallback(i, Fire.pump));
    fault.reset();
    const d = try a.requestDevice(i, .{});
    d.deinit();
}

test "fault: releasing the instance while a timed-out request is still queued completes it without writing into the dead frame" {
    fault.reset();
    defer fault.reset();
    const i = try inst();
    try timedOutAdapter(i);
    // The request was never pumped. Releasing the instance must complete it (the port cancels it), and the callback frees the
    // heap state the waiter handed over; a use of the dead frame or a double free would crash here.
    i.deinit();
    fault.reset();
    const j = try inst();
    defer j.deinit();
    const a = try Headless.requestAdapter(j);
    a.deinit();
}

// ---------------------------------------------------------------- faults raised inside the Zig port

fn portOnly() !void {
    if (gpu.impl != .port) return error.SkipZigTest;
}

const Made = enum { buffer, texture, view, shader_module, bind_group_layout, pipeline_layout, bind_group, compute_pipeline, render_pipeline, sampler };

/// The one binding of the compute shaders these tests use: a storage buffer for the compute stage.
const storage_entry: gpu.BindGroupLayoutEntry = .storageBuffer(0, .{ .compute = true }, false);

/// Creates one object of slice b or c2 (the Vulkan shader module, descriptor set layout, pipeline layout, descriptor set, compute
/// or render pipeline or sampler behind it) with the fault armed; what it needs is made before.
fn makeOneOfSliceB(h: *Headless, what: Made, driver_fault: fault.DriverFault, armed: bool) !void {
    const d = h.device;
    switch (what) {
        .shader_module => {
            if (armed) fault.failDriver(driver_fault, 0);
            const m = try d.createShaderModule(.{ .code = wgz_shaders.compute_round_trip });
            m.deinit();
        },
        .bind_group_layout => {
            if (armed) fault.failDriver(driver_fault, 0);
            const l = try d.createBindGroupLayout(.{ .entries = &.{storage_entry} });
            l.deinit();
        },
        .pipeline_layout => {
            const bgl = try d.createBindGroupLayout(.{ .entries = &.{storage_entry} });
            defer bgl.deinit();
            if (armed) fault.failDriver(driver_fault, 0);
            const l = try d.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
            l.deinit();
        },
        .bind_group => {
            const bgl = try d.createBindGroupLayout(.{ .entries = &.{storage_entry} });
            defer bgl.deinit();
            const buf = try d.createBuffer(.{ .size = 64, .usage = .{ .storage = true } });
            defer buf.deinit();
            if (armed) fault.failDriver(driver_fault, 0);
            const g = try d.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
            g.deinit();
        },
        .compute_pipeline => {
            const m = try d.createShaderModule(.{ .code = wgz_shaders.compute_round_trip });
            defer m.deinit();
            const bgl = try d.createBindGroupLayout(.{ .entries = &.{storage_entry} });
            defer bgl.deinit();
            const l = try d.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
            defer l.deinit();
            if (armed) fault.failDriver(driver_fault, 0);
            const p = try d.createComputePipeline(.{ .layout = l, .module = m, .entry_point = "main" });
            p.deinit();
        },
        .render_pipeline => {
            const m = try d.createShaderModule(.{ .code = wgz_shaders.tri });
            defer m.deinit();
            const l = try d.createPipelineLayout(.{ .bind_group_layouts = &.{} });
            defer l.deinit();
            if (armed) fault.failDriver(driver_fault, 0);
            const p = try d.createRenderPipeline(.{ .layout = l, .vertex = .{ .module = m, .entry_point = "vs" }, .fragment = .{ .module = m, .entry_point = "fs", .targets = &.{.{ .format = .rgba8_unorm }} } });
            p.deinit();
        },
        .sampler => {
            if (armed) fault.failDriver(driver_fault, 0);
            const smp = try d.createSampler(.{});
            smp.deinit();
        },
        .buffer, .texture, .view => unreachable,
    }
}

/// Creates one `what` with the fault armed (a view's texture is made before). A memory fault needs a creation that allocates
/// memory of its own, which a dedicated allocation (8 MiB and up) always does.
fn makeOne(h: *Headless, what: Made, driver_fault: fault.DriverFault, armed: bool) !void {
    const d = h.device;
    switch (what) {
        .buffer, .texture, .view => {},
        else => return makeOneOfSliceB(h, what, driver_fault, armed),
    }
    const big = driver_fault == .allocate_memory;
    if (what == .view) {
        const tex = try d.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .texture_binding = true } });
        defer tex.deinit();
        if (armed) fault.failDriver(driver_fault, 0);
        const view = try tex.createView(.{});
        view.deinit();
        return;
    }
    if (armed) fault.failDriver(driver_fault, 0);
    if (what == .buffer) {
        const b = try d.createBuffer(.{ .size = if (big) 8 << 20 else 256, .usage = .{ .copy_dst = true } });
        b.deinit();
    } else {
        const tex = try d.createTexture(.{ .size = if (big) .{ .width = 2048, .height = 1024 } else .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .copy_dst = true } });
        tex.deinit();
    }
}

test "fault: each failDriver creation fault makes an invalid object with an out_of_memory error, and the next creation succeeds" {
    try portOnly();
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const Case = struct { fault: fault.DriverFault, what: Made };
    const cases = [_]Case{
        .{ .fault = .create_object, .what = .buffer },
        .{ .fault = .create_object, .what = .texture },
        .{ .fault = .create_object, .what = .view },
        .{ .fault = .allocate_memory, .what = .buffer },
        .{ .fault = .allocate_memory, .what = .texture },
        .{ .fault = .create_object, .what = .shader_module },
        .{ .fault = .create_object, .what = .bind_group_layout },
        .{ .fault = .create_object, .what = .pipeline_layout },
        .{ .fault = .create_object, .what = .bind_group },
        .{ .fault = .create_object, .what = .compute_pipeline },
        .{ .fault = .create_object, .what = .render_pipeline },
        .{ .fault = .create_object, .what = .sampler },
    };
    // D3D12 makes no driver object for these: a view is a descriptor written into a heap (or nothing), a shader module a copy of
    // its containers, a bind group layout the sizes of its tables, a bind group a range of the device's heap, a sampler an entry
    // of the device's cache. No driver call can fail there, so the armed fault is never taken.
    const d3d12_driverless = [_]Made{ .view, .shader_module, .bind_group_layout, .bind_group, .sampler };
    for (cases) |case| {
        const fails = h.info.backend != .d3d12 or std.mem.indexOfScalar(Made, &d3d12_driverless, case.what) == null;
        for ([_]bool{ true, false }) |armed| {
            fault.reset();
            const before = h.error_count;
            try makeOne(&h, case.what, case.fault, armed);
            try t.expectEqual(armed and fails, fault.driverInjected());
            try t.expectEqual(before + @intFromBool(armed and fails), h.error_count);
            if (armed and fails) try t.expectEqual(gpu.ErrorType.out_of_memory, h.last_error_type);
        }
    }
    try t.expectEqual(@as(usize, 0), h.lost_count);
}

test "fault: a query set whose pool creation fails is an invalid object with an out_of_memory error, and the next one succeeds" {
    try portOnly();
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    for ([_]bool{ true, false }) |armed| {
        fault.reset();
        const before = h.error_count;
        if (armed) fault.failDriver(.create_object, 0);
        const qs = try h.device.createQuerySet(.{ .type = .timestamp, .count = 4 });
        qs.deinit();
        try t.expectEqual(armed, fault.driverInjected());
        try t.expectEqual(before + @intFromBool(armed), h.error_count);
        if (armed) try t.expectEqual(gpu.ErrorType.out_of_memory, h.last_error_type);
    }
    try t.expectEqual(@as(usize, 0), h.lost_count);
}

const MapRecord = struct {
    calls: usize = 0,
    status: gpu.MapStatus = .success,
    fn on(status: gpu.MapStatus, ctx: ?*anyopaque) void {
        const self: *MapRecord = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.status = status;
    }
};

test "fault: a device lost at submit aborts the pending map, reports the loss once and silences later calls" {
    try portOnly();
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const b = try h.device.createBuffer(.{ .size = 16, .usage = .{ .map_read = true, .copy_dst = true } });
    defer b.deinit();
    const other = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_src = true, .copy_dst = true } });
    defer other.deinit();
    var rec: MapRecord = .{};
    fault.failDriver(.queue_submit, 0);
    h.queue.writeBuffer(b, 0, &@as([16]u8, @splat(3)));
    b.mapAsync(.{ .read = true }, 0, 16, MapRecord.on, &rec); // waits for the write, so it submits it first, which fails
    try t.expect(fault.driverInjected());
    _ = h.device.poll(true);
    try t.expectEqual(@as(usize, 1), rec.calls);
    try t.expectEqual(gpu.MapStatus.aborted, rec.status);
    try t.expectEqual(@as(usize, 1), h.lost_count);
    try t.expectEqual(gpu.LostReason.unknown, h.lost_reason.?);
    try t.expect(std.mem.indexOf(u8, h.lostMessage(), "DeviceLost") != null);

    // A lost device takes calls silently and does nothing.
    fault.reset();
    const errors = h.error_count;
    const later = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    later.deinit();
    h.queue.writeBuffer(other, 0, &@as([16]u8, @splat(4)));
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    enc.copyBufferToBuffer(other, 0, b, 0, 16);
    const cb = try enc.finish();
    defer cb.deinit();
    h.queue.submit(&.{cb});
    try t.expect(h.device.poll(true));
    try t.expectError(error.MapFailed, b.mapBlocking(h.device, .{ .read = true }, 0, 16));
    try t.expectEqual(errors, h.error_count);
    try t.expectEqual(@as(usize, 1), h.lost_count);
}

test "fault: a hung submission makes poll(true) return within the lowered timeout with the device lost" {
    try portOnly();
    fault.reset();
    defer fault.reset();
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const b = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_dst = true } });
    defer b.deinit();
    fault.hangTimeoutMs(100);
    fault.hangAfterSubmit(0);
    h.queue.writeBuffer(b, 0, &@as([16]u8, @splat(5)));
    const t0 = sync.nowNs();
    try t.expect(h.device.poll(true)); // lost: nothing left that can finish
    const ms = @divTrunc(sync.nowNs() - t0, std.time.ns_per_ms);
    // The event is the timeout itself: the loss message names the lowered timeout, which only a `vkWaitSemaphores` that answered
    // VK_TIMEOUT produces. How long the driver took is no part of the proof (a driver may round a timeout down, and Vulkan only says
    // it "may be substantially longer"), so the clock bounds the test from above, to show the port did not wait out its 10 s default.
    try t.expect(ms < 5_000);
    try t.expectEqual(@as(usize, 1), h.lost_count);
    try t.expectEqual(gpu.LostReason.unknown, h.lost_reason.?);
    try t.expect(std.mem.indexOf(u8, h.lostMessage(), "hung") != null);
    try t.expect(std.mem.indexOf(u8, h.lostMessage(), "within 100 ms") != null);
}

/// `Headless.init` and a `readBuffer`, released again; any step may fail.
fn initAndRead() !void {
    var h: Headless = undefined;
    try h.init(.{});
    defer h.deinit();
    const src = try h.device.createBuffer(.{ .size = 16, .usage = .{ .copy_src = true, .copy_dst = true } });
    defer src.deinit();
    h.queue.writeBuffer(src, 0, &[_]u8{ 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16 });
    const got = try h.readBuffer(t.allocator, src, 16);
    defer t.allocator.free(got);
    if (!fault.hostAllocInjected()) try t.expectEqual(@as(u8, 16), got[15]);
}

test "fault: a host-allocation failure anywhere in Headless.init and readBuffer leaks nothing" {
    try portOnly();
    fault.reset();
    defer fault.reset();
    const live = fault.live();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failHostAlloc(k);
        initAndRead() catch {}; // a leak panics in the port's leak check when the instance goes
        try t.expectEqual(live, fault.live());
        if (!fault.hostAllocInjected()) break;
    }
    try t.expect(k > 20);
}
