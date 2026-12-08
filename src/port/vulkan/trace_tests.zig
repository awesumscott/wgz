//! The fake GPU's command trace (`gpu.trace`: every render pass begun and ended, draw, dispatch, barrier and query command it
//! executes, with the state each draw and dispatch runs with) over the failure sweeps' scenarios, compared with a recording made
//! before the port split moved the command recording behind `hal.zig` (`docs/design/d3d12-backend.md`, "Slices", S4), and over
//! scenarios of its own for what those leave out (depth-stencil and read-only aspects, multisampling, discards, integer clears,
//! timestamps, faults), recorded after the split's review left the earlier lines as they were. A change that alters what the port
//! records shows here as the first line that differs.
//!
//! To record again (only when the change is meant to alter the commands): run the port's unit tests with `WGZ_RECORD_TRACE` set to
//! a file, check its differences, and copy it over `testdata/fake_trace.txt`.
const std = @import("std");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const tft = @import("texture_fault_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const st = @import("surface_tests.zig");

const recording = @embedFile("../testdata/fake_trace.txt");

const Scenario = struct { name: []const u8, run: *const fn (std.mem.Allocator, fake.Config) anyerror!void };

/// Each slice's whole path once, with nothing failing, then this file's own.
const scenarios = [_]Scenario{
    .{ .name = "buffers", .run = bt.scenario },
    .{ .name = "textures", .run = tft.scenario },
    .{ .name = "compute", .run = ct.scenario },
    .{ .name = "render", .run = rt.scenario },
    .{ .name = "surface", .run = st.scenario },
    .{ .name = "attachments", .run = attachments },
    .{ .name = "timestamps", .run = timestamps },
    .{ .name = "faults", .run = faults },
};

/// The trace of every scenario, each under a header line.
fn traceAll(out: *std.ArrayList(u8)) !void {
    const saved = gpu.trace;
    defer gpu.trace = saved;
    gpu.trace = out;
    for (scenarios) |s| {
        try out.print(std.heap.page_allocator, "== {s}\n", .{s.name});
        try s.run(std.heap.page_allocator, .{});
    }
}

/// The 1-based number of the first line where `a` and `b` differ, or null when they are equal.
fn firstDifference(a: []const u8, b: []const u8) ?usize {
    var line: usize = 1;
    var i: usize = 0;
    while (i < a.len and i < b.len) : (i += 1) {
        if (a[i] != b[i]) return line;
        if (a[i] == '\n') line += 1;
    }
    return if (a.len == b.len) null else line;
}

fn lineAt(text: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, text, '\n');
    var i: usize = 1;
    while (it.next()) |l| : (i += 1) if (i == n) return l;
    return "(past the end)";
}

// ---------------------------------------------------------------- scenarios of their own

const c = @import("c");
const fault = @import("fault");
const port = @import("../port.zig");
const tt = @import("texture_tests.zig");
const dt = @import("driver_tests.zig");
const vc = @import("../vk.zig").c;

const attachment = c.WGPUTextureUsage_RenderAttachment;
const clear = c.WGPULoadOp_Clear;
const load = c.WGPULoadOp_Load;
const store = c.WGPUStoreOp_Store;
const discard = c.WGPUStoreOp_Discard;

fn colorOf(view: c.WGPUTextureView, lop: c.WGPULoadOp, sop: c.WGPUStoreOp, value: c.WGPUColor) c.WGPURenderPassColorAttachment {
    return .{ .view = view, .depthSlice = tt.undefined_u32, .loadOp = lop, .storeOp = sop, .clearValue = value };
}

/// Records an empty pass over `colors` and `ds` that writes `tw` into `enc`.
fn record(enc: c.WGPUCommandEncoder, colors: []const c.WGPURenderPassColorAttachment, ds: ?*const c.WGPURenderPassDepthStencilAttachment, tw: ?*const c.WGPUPassTimestampWrites) void {
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = colors.len, .colorAttachments = colors.ptr, .depthStencilAttachment = ds, .timestampWrites = tw };
    const p = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(p);
    port.wgpuRenderPassEncoderRelease(p);
}

/// Records an empty pass over `colors` and `ds` on a new encoder and submits it.
fn pass(rig: *bt.Rig, colors: []const c.WGPURenderPassColorAttachment, ds: ?*const c.WGPURenderPassDepthStencilAttachment) !void {
    const enc = rig.encoder();
    record(enc, colors, ds, null);
    try std.testing.expect(tt.submit(rig, enc));
}

fn multisampled(rig: *bt.Rig, fmt: c.WGPUTextureFormat) c.WGPUTexture {
    var d = tt.desc2d(4, 4, fmt, attachment);
    d.sampleCount = 4;
    return tt.texture(rig, d);
}

/// Render passes with what the sweeps' scenarios leave out: a depth-stencil attachment cleared, then with one aspect and then both
/// read-only, a read-only aspect nothing defined (zero-filled first), a discarded color attachment loaded again (a clear to zero),
/// a multisampled pass that resolves and discards, and an integer attachment's clear value.
fn attachments(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var rig: bt.Rig = undefined;
    try rig.initOn(cfg, parent, false);
    const color = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const ds = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, attachment);
    const fresh = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_Depth32Float, attachment);
    const ms_color = multisampled(&rig, tt.rgba8);
    const ms_depth = multisampled(&rig, c.WGPUTextureFormat_Depth32Float);
    const resolved = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const int = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_RGBA8Uint, attachment);
    const textures = [_]c.WGPUTexture{ color, ds, fresh, ms_color, ms_depth, resolved, int };
    var views: [textures.len]c.WGPUTextureView = undefined;
    for (textures, &views) |tex, *v| v.* = tt.viewOf(tex);
    const cv, const dsv, const fv, const mcv, const mdv, const rv, const iv = views;

    const red: c.WGPUColor = .{ .r = 1, .g = 0, .b = 0, .a = 1 };
    var both: c.WGPURenderPassDepthStencilAttachment = .{ .view = dsv, .depthLoadOp = clear, .depthStoreOp = store, .depthClearValue = 0.5, .stencilLoadOp = clear, .stencilStoreOp = store, .stencilClearValue = 3 };
    try pass(&rig, &.{colorOf(cv, clear, store, red)}, &both);
    var depth_read: c.WGPURenderPassDepthStencilAttachment = .{ .view = dsv, .depthReadOnly = 1, .stencilLoadOp = load, .stencilStoreOp = store };
    try pass(&rig, &.{colorOf(cv, load, discard, .{})}, &depth_read);
    const all_read: c.WGPURenderPassDepthStencilAttachment = .{ .view = dsv, .depthReadOnly = 1, .stencilReadOnly = 1 };
    try pass(&rig, &.{colorOf(cv, load, store, .{})}, &all_read);
    const unwritten: c.WGPURenderPassDepthStencilAttachment = .{ .view = fv, .depthReadOnly = 1 };
    try pass(&rig, &.{colorOf(cv, load, store, .{})}, &unwritten);
    var ms_c = colorOf(mcv, clear, discard, red);
    ms_c.resolveTarget = rv;
    const ms_d: c.WGPURenderPassDepthStencilAttachment = .{ .view = mdv, .depthLoadOp = clear, .depthStoreOp = discard, .depthClearValue = 1 };
    try pass(&rig, &.{ms_c}, &ms_d);
    try pass(&rig, &.{colorOf(iv, clear, store, .{ .r = 7, .g = 300, .b = -1, .a = 2 })}, null);

    for (views) |v| port.wgpuTextureViewRelease(v);
    for (textures) |tex| port.wgpuTextureRelease(tex);
    try rig.deinit();
}

/// Timestamps: a render pass and a compute pass that write their ends, and the resolve of the set, with the query it never wrote.
fn timestamps(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var config = cfg;
    var device = dt.fakeDevice("ts gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    device.desc.limits.timestampComputeAndGraphics = 1;
    device.desc.timestamp_valid_bits = 64;
    const devices = [_]fake.Device{device};
    config.devices = &devices;
    var rig: bt.Rig = undefined;
    try rig.initWith(config, parent, false, &.{c.WGPUFeatureName_TimestampQuery});
    const set = port.wgpuDeviceCreateQuerySet(rig.dev, &.{ .type = c.WGPUQueryType_Timestamp, .count = 5 });
    const out = rig.buffer(c.WGPUBufferUsage_QueryResolve | c.WGPUBufferUsage_CopySrc, 64);
    const color = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    const enc = rig.encoder();
    const render_tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 0, .endOfPassWriteIndex = 1 };
    record(enc, &.{colorOf(cv, clear, store, .{})}, null, &render_tw);
    const compute_tw: c.WGPUPassTimestampWrites = .{ .querySet = set, .beginningOfPassWriteIndex = 2, .endOfPassWriteIndex = 3 };
    const cp = port.wgpuCommandEncoderBeginComputePass(enc, &.{ .timestampWrites = &compute_tw });
    port.wgpuComputePassEncoderEnd(cp);
    port.wgpuComputePassEncoderRelease(cp);
    port.wgpuCommandEncoderResolveQuerySet(enc, set, 0, 5, out, 0);
    try std.testing.expect(tt.submit(&rig, enc));
    tt.poll(&rig);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(color);
    port.wgpuBufferRelease(out);
    port.wgpuQuerySetRelease(set);
    try rig.deinit();
}

/// Faults: a texture whose memory cannot be allocated, a pass on a good one, then a submission that loses the device and one after
/// the loss; only what reached the GPU is traced.
fn faults(parent: std.mem.Allocator, cfg: fake.Config) !void {
    var rig: bt.Rig = undefined;
    try rig.initOn(cfg, parent, false);
    defer fault.reset();
    fault.failDriver(.allocate_memory, 0);
    const lost_memory = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const color = tt.simple(&rig, 4, 4, tt.rgba8, attachment);
    const cv = tt.viewOf(color);
    try pass(&rig, &.{colorOf(cv, clear, store, .{ .r = 1, .g = 1, .b = 1, .a = 1 })}, null);
    fault.failDriver(.queue_submit, 0);
    try pass(&rig, &.{colorOf(cv, load, store, .{})}, null);
    try pass(&rig, &.{colorOf(cv, clear, store, .{})}, null);
    port.wgpuTextureViewRelease(cv);
    port.wgpuTextureRelease(color);
    port.wgpuTextureRelease(lost_memory);
    try rig.deinit();
}

// ---------------------------------------------------------------- tests

test "the first line that differs between two traces is found" {
    try std.testing.expect(firstDifference("a\nb\n", "a\nb\n") == null);
    try std.testing.expectEqual(@as(?usize, 2), firstDifference("a\nb\n", "a\nc\n"));
    try std.testing.expectEqual(@as(?usize, 3), firstDifference("a\nb\n", "a\nb\nc\n"));
    try std.testing.expectEqualStrings("b", lineAt("a\nb\n", 2));
    try std.testing.expectEqualStrings("(past the end)", lineAt("a\n", 5));
}

test "the fake's pass, draw, dispatch and barrier trace of the sweep scenarios equals the recording" {
    dt.usePath(false);
    defer dt.usePath(null);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(std.heap.page_allocator);
    try traceAll(&got);
    if (std.c.getenv("WGZ_RECORD_TRACE")) |path| {
        const f = std.c.fopen(path, "w") orelse return error.CannotRecord;
        _ = std.c.fwrite(got.items.ptr, 1, got.items.len, f);
        _ = std.c.fclose(f);
        return;
    }
    if (firstDifference(recording, got.items)) |n| {
        std.debug.print("the trace differs from testdata/fake_trace.txt at line {d}:\n  recorded: {s}\n  now:      {s}\n", .{ n, lineAt(recording, n), lineAt(got.items, n) });
        return error.TestUnexpectedResult;
    }
}

/// `trace` as the Vulkan 1.1 path records it, less what the paths encode apart: a read-only aspect is stored, since its render
/// passes have no `NONE`, and a barrier's masks are left out (the 1.1 path's are the first synchronization API's, one stage pair a
/// call, which the fake widens; the hazard model judges them by the same rules). Each barrier call and its counts stay.
fn asVulkan11(trace: []const u8) ![]u8 {
    const stored = try std.mem.replaceOwned(u8, std.heap.page_allocator, trace, "store=1000301000", "store=0");
    defer std.heap.page_allocator.free(stored);
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, stored, '\n');
    while (it.next()) |line| {
        const masks = for ([_][]const u8{ "  memory ", "  buffer ", "  image " }) |p| {
            if (std.mem.startsWith(u8, line, p)) break true;
        } else false;
        if (masks) continue;
        try out.appendSlice(std.heap.page_allocator, line);
        if (it.index != null) try out.append(std.heap.page_allocator, '\n');
    }
    return out.toOwnedSlice(std.heap.page_allocator);
}

test "on the Vulkan 1.1 path's render pass objects and barriers the trace is the recording, with each read-only aspect stored" {
    dt.usePath(true);
    defer dt.usePath(null);
    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(std.heap.page_allocator);
    try traceAll(&got);
    // The last scenario ran on render pass objects and the first synchronization API, never dynamic rendering or the second.
    try std.testing.expect(fake.seen.render_pass_begins != 0 and fake.seen.sync1_barriers != 0);
    try std.testing.expectEqual(@as(u32, 0), fake.seen.rendering_begins);
    try std.testing.expectEqual(@as(u32, 0), fake.seen.sync2_calls);
    const want = try asVulkan11(recording);
    defer std.heap.page_allocator.free(want);
    try std.testing.expect(std.mem.indexOf(u8, recording, "store=1000301000") != null); // the recording has read-only aspects
    const now = try asVulkan11(got.items);
    defer std.heap.page_allocator.free(now);
    if (firstDifference(want, now)) |n| {
        std.debug.print("the 1.1 path's trace differs from testdata/fake_trace.txt at line {d} (masks left out):\n  recorded: {s}\n  now:      {s}\n", .{ n, lineAt(want, n), lineAt(now, n) });
        return error.TestUnexpectedResult;
    }
}
