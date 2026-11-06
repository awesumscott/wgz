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
    if (!gpu.validates) return error.SkipZigTest;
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
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .less },
        .sample_count = pipe_samples,
    });
    defer pipe.deinit();

    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    var attachment = gpu.RenderPassColorAttachment.clear(color_view, .{ .a = 1 });
    attachment.resolve_target = resolve_view.handle;
    attachment.store_op = .discard; // only the resolved texture is kept
    const attachments = [_]gpu.RenderPassColorAttachment{attachment};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = .{ .view = depth_view, .depth_store_op = .discard } });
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
    if (!gpu.validates) return error.SkipZigTest;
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

// ---------------------------------------------------------------- depth / stencil

test "DepthStencilState defaults make an unused stencil correct and convert every field" {
    const d = (gpu.DepthStencilState{ .format = .depth24_plus }).toC();
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUTextureFormat_Depth24Plus), @as(u32, @intCast(d.format)));
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUOptionalBool_False), d.depthWriteEnabled);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUCompareFunction_Always), d.depthCompare);
    inline for (.{ d.stencilFront, d.stencilBack }) |f| {
        try std.testing.expectEqual(@as(u32, gpu.c.WGPUCompareFunction_Always), f.compare);
        try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Keep), f.failOp);
        try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Keep), f.depthFailOp);
        try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Keep), f.passOp);
    }
    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), d.stencilReadMask);
    try std.testing.expectEqual(@as(u32, 0xFFFF_FFFF), d.stencilWriteMask);
    try std.testing.expectEqual(@as(i32, 0), d.depthBias);
    try std.testing.expectEqual(@as(f32, 0), d.depthBiasSlopeScale);
    try std.testing.expectEqual(@as(f32, 0), d.depthBiasClamp);
    try std.testing.expectEqual(@as(?*anyopaque, null), @as(?*anyopaque, d.nextInChain));
}

test "DepthStencilState full setting converts to the C struct" {
    const d = (gpu.DepthStencilState{
        .format = .depth24_plus_stencil8,
        .depth_write_enabled = true,
        .depth_compare = .greater_equal,
        .stencil_front = .{ .compare = .equal, .fail_op = .zero, .depth_fail_op = .invert, .pass_op = .increment_wrap },
        .stencil_back = .{ .compare = .never, .fail_op = .replace, .depth_fail_op = .decrement_clamp, .pass_op = .decrement_wrap },
        .stencil_read_mask = 0x0F,
        .stencil_write_mask = 0xF0,
        .depth_bias = -3,
        .depth_bias_slope_scale = 1.5,
        .depth_bias_clamp = 0.25,
    }).toC();
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUTextureFormat_Depth24PlusStencil8), d.format);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUOptionalBool_True), d.depthWriteEnabled);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUCompareFunction_GreaterEqual), d.depthCompare);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUCompareFunction_Equal), d.stencilFront.compare);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Zero), d.stencilFront.failOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Invert), d.stencilFront.depthFailOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_IncrementWrap), d.stencilFront.passOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUCompareFunction_Never), d.stencilBack.compare);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_Replace), d.stencilBack.failOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_DecrementClamp), d.stencilBack.depthFailOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStencilOperation_DecrementWrap), d.stencilBack.passOp);
    try std.testing.expectEqual(@as(u32, 0x0F), d.stencilReadMask);
    try std.testing.expectEqual(@as(u32, 0xF0), d.stencilWriteMask);
    try std.testing.expectEqual(@as(i32, -3), d.depthBias);
    try std.testing.expectEqual(@as(f32, 1.5), d.depthBiasSlopeScale);
    try std.testing.expectEqual(@as(f32, 0.25), d.depthBiasClamp);
}

test "RenderPassDepthStencilAttachment defaults leave the stencil ops undefined" {
    const view: gpu.TextureView = .{ .handle = @ptrFromInt(8) };
    const a = (gpu.RenderPassDepthStencilAttachment{ .view = view }).toC();
    try std.testing.expectEqual(view.handle, a.view);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Clear), a.depthLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Store), a.depthStoreOp);
    try std.testing.expectEqual(@as(f32, 1.0), a.depthClearValue);
    try std.testing.expectEqual(@as(gpu.c.WGPUBool, 0), a.depthReadOnly);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Undefined), a.stencilLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Undefined), a.stencilStoreOp);
    try std.testing.expectEqual(@as(u32, 0), a.stencilClearValue);
    try std.testing.expectEqual(@as(gpu.c.WGPUBool, 0), a.stencilReadOnly);
    try std.testing.expectEqual(@as(?*anyopaque, null), @as(?*anyopaque, a.nextInChain));
}

test "RenderPassDepthStencilAttachment full setting and read-only aspects" {
    const view: gpu.TextureView = .{ .handle = @ptrFromInt(8) };
    const a = (gpu.RenderPassDepthStencilAttachment{
        .view = view,
        .depth_load_op = .load,
        .depth_store_op = .discard,
        .depth_clear_value = 0.5,
        .stencil_load_op = .clear,
        .stencil_store_op = .store,
        .stencil_clear_value = 7,
    }).toC();
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Load), a.depthLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Discard), a.depthStoreOp);
    try std.testing.expectEqual(@as(f32, 0.5), a.depthClearValue);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Clear), a.stencilLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Store), a.stencilStoreOp);
    try std.testing.expectEqual(@as(u32, 7), a.stencilClearValue);

    // A read-only aspect must leave its ops undefined whatever they were set to.
    const ro = (gpu.RenderPassDepthStencilAttachment{ .view = view, .depth_read_only = true, .stencil_load_op = .load, .stencil_store_op = .store, .stencil_read_only = true }).toC();
    try std.testing.expectEqual(@as(gpu.c.WGPUBool, 1), ro.depthReadOnly);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Undefined), ro.depthLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Undefined), ro.depthStoreOp);
    try std.testing.expectEqual(@as(gpu.c.WGPUBool, 1), ro.stencilReadOnly);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPULoadOp_Undefined), ro.stencilLoadOp);
    try std.testing.expectEqual(@as(u32, gpu.c.WGPUStoreOp_Undefined), ro.stencilStoreOp);
}

const depth_size = 32;

const reversed_z_wgsl =
    \\struct VO { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> VO {
    \\    // Instance 0: nearer in reversed Z (z 0.7), red, lower-left half. Instance 1: farther (z 0.3), blue, covers everything.
    \\    var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    var o: VO;
    \\    if (inst == 0u) { o.pos = vec4f(half[i], 0.7, 1.0); o.color = vec4f(1.0, 0.0, 0.0, 1.0); }
    \\    else { o.pos = vec4f(all[i], 0.3, 1.0); o.color = vec4f(0.0, 0.0, 1.0, 1.0); }
    \\    return o;
    \\}
    \\@fragment fn fs(v: VO) -> @location(0) vec4f { return v.color; }
;

test "depth: reversed Z (clear 0, compare greater) keeps the nearer triangle drawn first" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const size: gpu.Extent3D = .{ .width = depth_size, .height = depth_size };
    const color = try h.device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const depth = try h.device.createTexture(.{ .size = size, .format = .depth32_float, .usage = .{ .render_attachment = true } });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const module = try h.device.createShaderModule(.{ .wgsl = reversed_z_wgsl });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .greater },
    });
    defer pipe.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(color_view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{
        .color_attachments = &attachments,
        .depth_stencil = .{ .view = depth_view, .depth_clear_value = 0.0, .depth_store_op = .discard },
    });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const px = try h.readTexture(alloc, color);
    defer alloc.free(px);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, &pixel(px, depth_size, 4, 28));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, &pixel(px, depth_size, 28, 4));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

const stencil_wgsl =
    \\@vertex fn vs(@builtin(vertex_index) i: u32, @builtin(instance_index) inst: u32) -> @builtin(position) vec4f {
    \\    var half = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(1.0, -1.0), vec2f(-1.0, 1.0));
    \\    var all = array<vec2f, 3>(vec2f(-1.0, -1.0), vec2f(3.0, -1.0), vec2f(-1.0, 3.0));
    \\    if (inst == 0u) { return vec4f(half[i], 0.5, 1.0); }
    \\    return vec4f(all[i], 0.5, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return vec4f(0.0, 1.0, 0.0, 1.0); }
;

test "stencil: a replace draw with reference 1 marks a region and an equal-1 draw colours only inside it" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const size: gpu.Extent3D = .{ .width = depth_size, .height = depth_size };
    const color = try h.device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const ds = try h.device.createTexture(.{ .size = size, .format = .depth24_plus_stencil8, .usage = .{ .render_attachment = true } });
    defer ds.deinit();
    const ds_view = try ds.createView(.{});
    defer ds_view.deinit();
    const module = try h.device.createShaderModule(.{ .wgsl = stencil_wgsl });
    defer module.deinit();
    const mask_targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm, .write_mask = .{} }};
    const mask_face: gpu.StencilFaceState = .{ .pass_op = .replace };
    const mask_pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &mask_targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = mask_face, .stencil_back = mask_face },
    });
    defer mask_pipe.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const read_face: gpu.StencilFaceState = .{ .compare = .equal };
    const read_pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = read_face, .stencil_back = read_face },
    });
    defer read_pipe.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(color_view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{
        .color_attachments = &attachments,
        .depth_stencil = .{ .view = ds_view, .depth_store_op = .discard, .stencil_load_op = .clear, .stencil_store_op = .discard },
    });
    pass.setStencilReference(1);
    pass.setPipeline(mask_pipe);
    pass.draw(3, 1, 0, 0);
    pass.setPipeline(read_pipe);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const px = try h.readTexture(alloc, color);
    defer alloc.free(px);
    try std.testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, &pixel(px, depth_size, 4, 28));
    try std.testing.expectEqualSlices(u8, &.{ 0, 0, 0, 255 }, &pixel(px, depth_size, 28, 4));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "depth-only attachment with stencil ops left at their defaults validates cleanly" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const size: gpu.Extent3D = .{ .width = depth_size, .height = depth_size };
    inline for (.{ gpu.TextureFormat.depth32_float, gpu.TextureFormat.depth16_unorm, gpu.TextureFormat.depth24_plus }) |fmt| {
        const depth = try h.device.createTexture(.{ .size = size, .format = fmt, .usage = .{ .render_attachment = true } });
        defer depth.deinit();
        const view = try depth.createView(.{});
        defer view.deinit();
        const module = try h.device.createShaderModule(.{ .wgsl = stencil_wgsl });
        defer module.deinit();
        const pipe = try h.device.createRenderPipeline(.{
            .vertex = .{ .module = module, .entry_point = "vs" },
            .depth_stencil = .{ .format = fmt, .depth_write_enabled = true, .depth_compare = .less },
        });
        defer pipe.deinit();
        const enc = try h.device.createCommandEncoder(null);
        defer enc.deinit();
        const pass = try enc.beginRenderPass(.{ .color_attachments = &.{}, .depth_stencil = .{ .view = view } });
        pass.setPipeline(pipe);
        pass.draw(3, 1, 0, 0);
        pass.end();
        pass.deinit();
        try h.submitAndWait(enc);
        _ = h.device.poll(true);
        h.instance.processEvents();
        try std.testing.expectEqual(@as(usize, 0), h.error_count);
    }
}
