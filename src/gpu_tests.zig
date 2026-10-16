//! Headless GPU tests: render-to-texture and compute, read back and assert pixels/values.
//! On Linux they run on the software adapter (lavapipe); on Windows on the real GPU (D3D12).
const std = @import("std");
const gpu = @import("gpu.zig");
const Headless = @import("headless.zig");

const alloc = std.testing.allocator;

fn startHeadless(h: *Headless, opts: Headless.Options) !void {
    try h.init(opts);
}

test "wgpu-native links and creates an instance" {
    const inst = try gpu.Instance.init();
    inst.deinit();
}

test "headless: device without a surface and adapter info" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    try std.testing.expect(h.info.name().len > 0);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

const tri_wgsl =
    \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    \\    var p = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    return vec4f(p[i], 0.0, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(1.0, 0.0, 0.0, 1.0); }
;

fn pixel(data: []const u8, w: u32, x: u32, y: u32) [4]u8 {
    return data[(y * w + x) * 4 ..][0..4].*;
}

test "render a triangle to a texture and read pixels back" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();

    const tex = try h.device.createTexture(.{
        .size = .{ .width = 64, .height = 64 },
        .format = .rgba8_unorm,
        .usage = .{ .render_attachment = true, .copy_src = true },
    });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();

    const module = try h.device.createShaderModule(.{ .wgsl = tri_wgsl });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    defer pipe.deinit();

    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .b = 1, .a = 1 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    _ = gpu.takeWork();
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 4, 0, 0);
    const work = gpu.takeWork();
    try std.testing.expectEqual(@as(u64, 2), work.draws);
    try std.testing.expectEqual(@as(u64, 5), work.instances);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);

    const px = try h.readTexture(alloc, tex);
    defer alloc.free(px);
    try std.testing.expectEqual(@as(usize, 64 * 64 * 4), px.len);
    // Bottom-left is inside the triangle, top-right is outside (clear color).
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, &pixel(px, 64, 4, 60));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, &pixel(px, 64, 60, 4));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "work counters count draws, instances and uploaded bytes per thread" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    _ = gpu.takeWork();
    const buf = try h.device.createBuffer(.{ .size = 64, .usage = .{ .copy_dst = true } });
    defer buf.deinit();
    const q = h.device.queue();
    defer q.deinit();
    q.writeBuffer(buf, 0, &@as([48]u8, @splat(0)));
    const tex = try h.device.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_dst = true } });
    defer tex.deinit();
    q.writeTexture(.{ .texture = tex }, &@as([64]u8, @splat(0)), .{ .bytes_per_row = 16, .rows_per_image = 4 }, .{ .width = 4, .height = 4 });
    const w = gpu.takeWork();
    try std.testing.expectEqual(@as(u64, 48 + 64), w.bytes_uploaded);
    try std.testing.expectEqual(@as(u64, 0), w.draws);
    try std.testing.expectEqual(@as(u64, 0), gpu.takeWork().bytes_uploaded);
}

test "render with a vertex buffer, uniform buffer and explicit layouts" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();

    const wgsl =
        \\struct U { color: vec4f }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@vertex fn vs(@location(0) p: vec2f) -> @builtin(position) vec4f { return vec4f(p, 0.0, 1.0); }
        \\@fragment fn fs() -> @location(0) vec4f { return u.color; }
    ;
    const module = try h.device.createShaderModule(.{ .wgsl = wgsl });
    defer module.deinit();
    const bgl = try h.device.createBindGroupLayout(.{ .entries = &.{.uniformBuffer(0, .{ .fragment = true })} });
    defer bgl.deinit();
    const layout = try h.device.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
    defer layout.deinit();
    const attrs = [_]gpu.VertexAttribute{.{ .format = .float32x2, .offset = 0, .shader_location = 0 }};
    const vbufs = [_]gpu.VertexBufferLayout{.init(8, .vertex, &attrs)};
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .layout = layout,
        .vertex = .{ .module = module, .entry_point = "vs", .buffers = &vbufs },
        .primitive = .{ .topology = .triangle_strip },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    defer pipe.deinit();

    // A quad covering the whole target as a triangle strip.
    const verts = [_]f32{ -1, -1, 1, -1, -1, 1, 1, 1 };
    const vb = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(verts)), .usage = .{ .vertex = true, .copy_dst = true } });
    defer vb.deinit();
    h.queue.writeBuffer(vb, 0, std.mem.sliceAsBytes(&verts));
    const color = [4]f32{ 0, 1, 0, 1 };
    const ub = try h.device.createBuffer(.{ .size = 16, .usage = .{ .uniform = true, .copy_dst = true } });
    defer ub.deinit();
    h.queue.writeBuffer(ub, 0, std.mem.sliceAsBytes(&color));
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, ub, 0, gpu.whole_size)} });
    defer group.deinit();

    const tex = try h.device.createTexture(.{ .size = .{ .width = 16, .height = 16 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{})};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.setVertexBuffer(0, vb, 0, gpu.whole_size);
    pass.draw(4, 1, 0, 0);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);

    const px = try h.readTexture(alloc, tex);
    defer alloc.free(px);
    for ([_][2]u32{ .{ 0, 0 }, .{ 8, 8 }, .{ 15, 15 } }) |p|
        try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, &pixel(px, 16, p[0], p[1]));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: storage buffer round trip" {
    try computeRoundTrip(.{});
}

test "compute: storage buffer round trip on Vulkan (Windows only; the default there is D3D12)" {
    if (@import("builtin").target.os.tag != .windows) return error.SkipZigTest;
    try computeRoundTrip(.{ .backend = .vulkan });
}

fn computeRoundTrip(opts: Headless.Options) !void {
    var h: Headless = undefined;
    try startHeadless(&h, opts);
    defer h.deinit();

    const wgsl =
        \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
        \\@compute @workgroup_size(8) fn main(@builtin(global_invocation_id) id: vec3u) {
        \\    data[id.x] = data[id.x] * 2u + 1u;
        \\}
    ;
    const module = try h.device.createShaderModule(.{ .wgsl = wgsl });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();

    var input: [32]u32 = undefined;
    for (&input, 0..) |*v, i| v.* = @intCast(i);
    const buf = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(input)), .usage = .{ .storage = true, .copy_dst = true, .copy_src = true } });
    defer buf.deinit();
    h.queue.writeBuffer(buf, 0, std.mem.sliceAsBytes(&input));

    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
    defer group.deinit();

    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(null);
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(4, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);

    const bytes = try h.readBuffer(alloc, buf, @sizeOf(@TypeOf(input)));
    defer alloc.free(bytes);
    const out = std.mem.bytesAsSlice(u32, bytes);
    for (out, 0..) |v, i| try std.testing.expectEqual(@as(u32, @intCast(i * 2 + 1)), v);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// Dispatches a WGSL compute shader that writes `value(x, y)` into a w*h storage texture of `format`
/// and returns the readback. `wgsl_format` is the WGSL texel format name.
fn storageTextureRun(h: *Headless, format: gpu.TextureFormat, wgsl_format: []const u8, store: []const u8) ![]u8 {
    const src = try alloc.print(
        \\@group(0) @binding(0) var out: texture_storage_2d<{s}, write>;
        \\@compute @workgroup_size(4, 4) fn main(@builtin(global_invocation_id) id: vec3u) {{
        \\    textureStore(out, vec2i(id.xy), {s});
        \\}}
    , .{ wgsl_format, store });
    defer alloc.free(src);
    const module = try h.device.createShaderModule(.{ .wgsl = src });
    defer module.deinit();
    const bgl = try h.device.createBindGroupLayout(.{ .entries = &.{.storageTexture(0, .{ .compute = true }, .write_only, format, .@"2d")} });
    defer bgl.deinit();
    const layout = try h.device.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
    defer layout.deinit();
    const pipe = try h.device.createComputePipeline(.{ .layout = layout, .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 8, .height = 8 }, .format = format, .usage = .{ .storage_binding = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.view(0, view)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(null);
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(2, 2, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    return h.readTexture(alloc, tex);
}

test "compute: write an r32float storage texture" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const bytes = try storageTextureRun(&h, .r32_float, "r32float", "vec4f(f32(id.x) + f32(id.y) * 100.0, 0.0, 0.0, 0.0)");
    defer alloc.free(bytes);
    const vals = std.mem.bytesAsSlice(f32, bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqual(@as(f32, @floatFromInt(x + y * 100)), vals[y * 8 + x]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: write an r8unorm storage texture (needs texture-formats-tier1)" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.texture_formats_tier1} });
    defer h.deinit();
    if (!h.has(.texture_formats_tier1)) {
        return error.SkipZigTest;
    }
    const bytes = try storageTextureRun(&h, .r8_unorm, "r8unorm", "vec4f(f32(id.x) / 255.0, 0.0, 0.0, 0.0)");
    defer alloc.free(bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqual(@as(u8, @intCast(x)), bytes[y * 8 + x]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "uncaptured validation errors reach the error callback" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    // Zero usage is a validation error.
    const bad = try h.device.createBuffer(.{ .size = 16, .usage = .{} });
    defer bad.deinit();
    _ = h.device.poll(true);
    h.instance.processEvents();
    try std.testing.expect(h.error_count > 0);
    try std.testing.expect(h.lastError().len > 0);
}

// ---------------------------------------------------------------- GPU timer

const GpuTimer = @import("gpu_timer.zig").GpuTimer;

/// Records and submits one frame of `passes` timed render passes (each draws a full-target triangle) and returns whether it was timed.
fn timedFrame(h: *Headless, timer: *GpuTimer, view: gpu.TextureView, pipe: gpu.RenderPipeline, passes: u32) !bool {
    const timed = timer.beginFrame();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    for (0..passes) |i| {
        const attachments = [_]gpu.RenderPassColorAttachment{if (i == 0) .clear(view, .{ .a = 1 }) else .load(view)};
        const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .timestamp_writes = timer.nextInterval(@intCast(10 + i)) });
        pass.pushDebugGroup("test group");
        pass.setPipeline(pipe);
        pass.draw(3, 1, 0, 0);
        pass.popDebugGroup();
        pass.end();
        pass.deinit();
    }
    timer.endFrame(enc);
    const cb = try enc.finish();
    defer cb.deinit();
    h.queue.submit(&.{cb});
    timer.submitted();
    return timed;
}

fn timerTarget(h: *Headless) !struct { tex: gpu.Texture, view: gpu.TextureView, pipe: gpu.RenderPipeline, module: gpu.ShaderModule } {
    const tex = try h.device.createTexture(.{ .size = .{ .width = 256, .height = 256 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
    const view = try tex.createView(.{});
    const module = try h.device.createShaderModule(.{ .wgsl = tri_wgsl });
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    return .{ .tex = tex, .view = view, .pipe = pipe, .module = module };
}

test "gpu timer: absent timestamp-query feature reports unsupported and times nothing" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    var timer: GpuTimer = undefined;
    try std.testing.expect(!try timer.init(h.device, h.queue));
}

test "gpu timer: per-pass intervals arrive nonzero and plausible a frame or two late" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    var timer: GpuTimer = undefined;
    try std.testing.expect(try timer.init(h.device, h.queue));
    defer timer.deinit();
    const t = try timerTarget(&h);
    defer {
        t.pipe.deinit();
        t.module.deinit();
        t.view.deinit();
        t.tex.deinit();
    }

    var got: ?GpuTimer.Result = null;
    var frames: u32 = 0;
    while (got == null and frames < 50) : (frames += 1) {
        try std.testing.expect(try timedFrame(&h, &timer, t.view, t.pipe, 3));
        _ = h.device.poll(true);
        got = timer.collect();
    }
    const r = got orelse return error.NoTimingResult;
    try std.testing.expectEqual(@as(u32, 3), r.count);
    try std.testing.expectEqualSlices(u8, &.{ 10, 11, 12 }, r.tags[0..3]);
    var total: u64 = 0;
    for (r.ns[0..r.count]) |ns| {
        try std.testing.expect(ns < std.time.ns_per_s);
        total += ns;
    }
    try std.testing.expect(total > 0);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "gpu timer: a busy ring skips timing instead of stalling, and slots recycle" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    var timer: GpuTimer = undefined;
    try std.testing.expect(try timer.init(h.device, h.queue));
    defer timer.deinit();
    const t = try timerTarget(&h);
    defer {
        t.pipe.deinit();
        t.module.deinit();
        t.view.deinit();
        t.tex.deinit();
    }
    // Never polling: maps cannot complete, so after `frames_in_flight` timed frames the next ones are untimed.
    var timed: u32 = 0;
    for (0..GpuTimer.frames_in_flight + 3) |_| {
        if (try timedFrame(&h, &timer, t.view, t.pipe, 1)) timed += 1;
    }
    try std.testing.expectEqual(GpuTimer.frames_in_flight, timed);
    try std.testing.expect(timer.pending());
    _ = h.device.poll(true);
    try std.testing.expect(timer.collect() != null);
    try std.testing.expect(try timedFrame(&h, &timer, t.view, t.pipe, 1));
    _ = h.device.poll(true);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "requestDevice: an optional feature the adapter has is enabled, one it lacks is dropped" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    var have: ?gpu.Feature = null;
    var lack: ?gpu.Feature = null;
    for (std.enums.values(gpu.Feature)) |f| {
        if (h.adapter.hasFeature(f)) have = f else lack = f;
    }
    const f = have orelse return error.SkipZigTest;
    var feats: [2]gpu.Feature = .{ f, lack orelse f };
    const dev = try h.adapter.requestDevice(h.instance, .{ .optional_features = feats[0..if (lack == null) 1 else 2] });
    defer dev.deinit();
    try std.testing.expect(dev.hasFeature(f));
    if (lack) |l| try std.testing.expect(!dev.hasFeature(l));
}

test "gpu timer: a frame that records no interval frees its slot and stays untimed" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    var timer: GpuTimer = undefined;
    try std.testing.expect(try timer.init(h.device, h.queue));
    defer timer.deinit();
    for (0..GpuTimer.frames_in_flight + 2) |_| {
        try std.testing.expect(timer.beginFrame());
        try std.testing.expect(timer.hasInterval());
        const enc = try h.device.createCommandEncoder(null);
        defer enc.deinit();
        timer.endFrame(enc);
        try std.testing.expect(!timer.hasInterval());
        try std.testing.expect(!timer.pending());
    }
}

// ---------------------------------------------------------------- MSAA

const msaa_wgsl =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\    // Instance 0: near (z 0.3), red, lower-left half. Instance 1: far (z 0.7), blue, covers everything.
    \\    var near = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var far = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    var o: VO;
    \\    if (inst == 0u) { o.pos = vec4f(near[i], 0.3, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\    else { o.pos = vec4f(far[i], 0.7, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\    return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

const msaa_size = 64;

/// Draws the near (red) triangle before the far (blue) one into 4x MSAA color + depth, resolving into `resolved` (1x, `copy_src`).
/// With `submit` false the encoder is only finished (wgpu-native panics when a submitted buffer is invalid).
fn msaaFrame(h: *Headless, pipe_samples: u32, submit: bool, resolved: gpu.Texture) !void {
    const size: gpu.Extent3D = .{ .width = msaa_size, .height = msaa_size };
    const color = try h.device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const depth = try h.device.createTexture(.{ .size = size, .format = .depth32_float, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const resolve_view = try resolved.createView(.{});
    defer resolve_view.deinit();

    const module = try h.device.createShaderModule(.{ .wgsl = msaa_wgsl });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const ds: gpu.c.WGPUDepthStencilState = .{ .format = @backingInt(gpu.TextureFormat.depth32_float), .depthWriteEnabled = gpu.c.WGPUOptionalBool_True, .depthCompare = gpu.c.WGPUCompareFunction_Less };
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = &ds,
        .sample_count = pipe_samples,
    });
    defer pipe.deinit();

    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    var attachment = gpu.RenderPassColorAttachment.clear(color_view, .{ .a = 1 });
    attachment.resolve_target = resolve_view.handle;
    attachment.store_op = .discard; // only the resolved texture is kept
    const attachments = [_]gpu.RenderPassColorAttachment{attachment};
    const dsa: gpu.c.WGPURenderPassDepthStencilAttachment = .{ .view = depth_view.handle, .depthLoadOp = gpu.c.WGPULoadOp_Clear, .depthStoreOp = gpu.c.WGPUStoreOp_Discard, .depthClearValue = 1.0 };
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = &dsa });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0); // near first: without a working depth test the far triangle would overwrite it
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    if (submit) try h.submitAndWait(enc) else (try enc.finish()).deinit();
}

test "msaa: 4x color and depth resolve into a 1x texture with the depth test applied and blended edges" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const resolved = try h.device.createTexture(.{ .size = .{ .width = msaa_size, .height = msaa_size }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer resolved.deinit();
    try msaaFrame(&h, 4, true, resolved);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);

    const px = try h.readTexture(alloc, resolved);
    defer alloc.free(px);
    // Lower-left is covered by both triangles: the nearer red one wins. Upper-right only by the far blue one.
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, &pixel(px, msaa_size, 8, 56));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, &pixel(px, msaa_size, 56, 8));
    // Along the red/blue diagonal, partial coverage resolves to a mix of both; a 1x render has only pure pixels.
    var blended: usize = 0;
    for (0..msaa_size) |y| {
        const p = pixel(px, msaa_size, @intCast(y), @intCast(y));
        if (p[0] > 0 and p[0] < 255 and p[2] > 0 and p[2] < 255) blended += 1;
    }
    try std.testing.expect(blended > 0);
}

test "msaa: a 1x pipeline against 4x attachments is a captured validation error at finish" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const resolved = try h.device.createTexture(.{ .size = .{ .width = msaa_size, .height = msaa_size }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer resolved.deinit();
    try msaaFrame(&h, 1, false, resolved);
    _ = h.device.poll(true);
    h.instance.processEvents();
    try std.testing.expect(h.error_count > 0);
}
