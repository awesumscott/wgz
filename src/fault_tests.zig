//! Tests of the GPU creation fault seam and of the wgz cleanup it reaches.
const std = @import("std");
const builtin = @import("builtin");
const gpu = @import("gpu.zig");
const GpuTimer = @import("gpu_timer.zig").GpuTimer;
const Headless = @import("headless.zig");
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

const tiny_wgsl =
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f { return vec4f(0.0, 0.0, 0.0, 1.0); }
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0); }
    \\@compute @workgroup_size(1) fn cs() {}
;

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
    const sm = try d.createShaderModule(.{ .wgsl = tiny_wgsl });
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
    const cpass = try enc.beginComputePass(null);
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

test "fault: a blocking adapter or device request whose callback never fires times out" {
    fault.reset();
    defer fault.reset();
    // The port has no software adapter on Windows (wgpu-native picks WARP there).
    const fallback = builtin.target.os.tag == .linux;
    const i = try inst();
    defer i.deinit();
    fault.limitSpins(50);
    fault.stallNext();
    try t.expectError(error.Timeout, i.requestAdapter(.{ .force_fallback_adapter = fallback }));
    fault.reset();
    const a = try i.requestAdapter(.{ .force_fallback_adapter = fallback });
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
    const a = try i.requestAdapter(.{ .force_fallback_adapter = builtin.target.os.tag == .linux });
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
    const a = try j.requestAdapter(.{ .force_fallback_adapter = builtin.target.os.tag == .linux });
    a.deinit();
}
