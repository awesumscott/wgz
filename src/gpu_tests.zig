//! Headless GPU tests: render-to-texture and compute, read back and assert pixels/values.
//! On Linux they run on the software adapter (lavapipe); on Windows on the real GPU (D3D12).
const std = @import("std");
const gpu = @import("gpu.zig");
const sync = @import("wgz_input").sync;
const Headless = @import("headless.zig");
const wgz_shaders = @import("wgz_shaders");
const timing_check = @import("timing_check.zig");
const occlusion_check = @import("occlusion_check.zig");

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
    try std.testing.expectEqual(@as(usize, 0), h.lost_count);
}

const LostRecord = struct {
    calls: usize = 0,
    reason: gpu.LostReason = .unknown,
    fn on(reason: gpu.LostReason, _: []const u8, ctx: ?*anyopaque) void {
        const self: *LostRecord = @ptrCast(@alignCast(ctx.?));
        self.calls += 1;
        self.reason = reason;
    }
};

test "on_lost: releasing a device reports it destroyed once on the port, and not at all on wgpu-native" {
    var rec: LostRecord = .{};
    const inst = try gpu.Instance.init();
    defer inst.deinit();
    const adapter = try Headless.requestAdapter(inst);
    defer adapter.deinit();
    const device = try adapter.requestDevice(inst, .{ .on_lost = LostRecord.on, .on_lost_ctx = &rec });
    _ = device.poll(true);
    inst.processEvents();
    try std.testing.expectEqual(@as(usize, 0), rec.calls);
    device.deinit();
    inst.processEvents();
    // wgpu-native v29 never reports a released device (measured: not by processEvents, nor by releasing the instance).
    try std.testing.expectEqual(@as(usize, @intFromBool(gpu.impl == .port)), rec.calls);
    if (rec.calls != 0) try std.testing.expectEqual(gpu.LostReason.destroyed, rec.reason);
}

test "shader module: a descriptor takes the generated ShaderCode, with or without a label" {
    comptime std.debug.assert(@TypeOf(@as(gpu.ShaderModuleDescriptor, undefined).code) == gpu.ShaderCode);
    comptime std.debug.assert(@TypeOf(wgz_shaders.tri) == gpu.ShaderCode);
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const labelled = try h.device.createShaderModule(.{ .label = "tri", .code = wgz_shaders.tri });
    labelled.deinit();
    const plain = try h.device.createShaderModule(.{ .code = wgz_shaders.tri });
    plain.deinit();
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

fn pixel(data: []const u8, w: u32, x: u32, y: u32) [4]u8 {
    return data[(y * w + x) * 4 ..][0..4].*;
}

test "render a triangle to a texture and read pixels back" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    try drawTriangle(&h);
}

/// Draws `tri` into a 64x64 texture on `h`'s device and checks a pixel inside it and one outside.
fn drawTriangle(h: *Headless) !void {
    const tex = try h.device.createTexture(.{
        .size = .{ .width = 64, .height = 64 },
        .format = .rgba8_unorm,
        .usage = .{ .render_attachment = true, .copy_src = true },
    });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();

    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.tri });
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

    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.uniform_color });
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

test "compute: storage buffer round trip on Vulkan (wgpu-native on Windows, whose default there is D3D12; each port leg has its own adapter)" {
    if (@import("builtin").target.os.tag != .windows or gpu.impl == .port) return error.SkipZigTest;
    try computeRoundTrip(.{ .backend = .vulkan });
}

fn computeRoundTrip(opts: Headless.Options) !void {
    var h: Headless = undefined;
    try startHeadless(&h, opts);
    defer h.deinit();
    try computeRoundTripOn(&h);
}

/// The round trip of `compute_round_trip` on `h`'s device: each of 32 words becomes twice itself plus one.
fn computeRoundTripOn(h: *Headless) !void {
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.compute_round_trip });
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
    const pass = try enc.beginComputePass(.{});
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

test "headless: the same feature listed over and over fits, and a feature a requested one implies is had" {
    // More entries than there are features, as a caller passing a long list twice would.
    var many: [64]gpu.Feature = @splat(.multi_draw_indirect_count);
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &many });
    defer h.deinit();
    if (!h.has(.multi_draw_indirect_count)) return error.SkipZigTest;
    // `multi_draw_indirect_count` implies `multi_draw_indirect`, which the device has although nobody listed it.
    try std.testing.expect(h.has(.multi_draw_indirect));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: workgroup memory starts at zero in every workgroup (on the port's Vulkan 1.1 path, zeroed by the shader)" {
    // `WGZ_VK_FORCE_1_1=1 zig build test` runs this on the 1.1 path, whose words zero the memory themselves and whose device
    // does not enable `shaderZeroInitializeWorkgroupMemory`. wgpu-native with WGSL: on lavapipe it hands a workgroup the memory an
    // earlier one left (measured 2026-12-07: invocation 0 reads 134). With SPIR-V naga takes the 1.1 words, which zero it.
    if (gpu.impl == .wgpu_native and @import("shader_abi").format == .wgsl) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.workgroup_zero });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const groups = 64;
    const size = groups * 16 * @sizeOf(u32);
    const buf = try h.device.createBuffer(.{ .size = size, .usage = .{ .storage = true, .copy_src = true } });
    defer buf.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
    defer group.deinit();
    // Twice, so the second dispatch's workgroups may meet memory the first left non-zero.
    for (0..2) |_| {
        const enc = try h.device.createCommandEncoder(null);
        defer enc.deinit();
        const pass = try enc.beginComputePass(.{});
        pass.setPipeline(pipe);
        pass.setBindGroup(0, group);
        pass.dispatchWorkgroups(groups, 1, 1);
        pass.end();
        pass.deinit();
        try h.submitAndWait(enc);
        const bytes = try h.readBuffer(alloc, buf, size);
        defer alloc.free(bytes);
        for (std.mem.bytesAsSlice(u32, bytes)) |v| try std.testing.expectEqual(@as(u32, 0), v);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: a workgroup sums its words in shared memory behind barriers, and reads a neighbour's storage write after a storage barrier" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.workgroup_reduce });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const groups = 4;
    var input: [groups * 64]u32 = undefined;
    for (&input, 0..) |*w, k| w.* = @intCast(k);
    const src = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(input)), .usage = .{ .storage = true, .copy_dst = true } });
    defer src.deinit();
    h.queue.writeBuffer(src, 0, std.mem.sliceAsBytes(&input));
    const size = groups * 128 * @sizeOf(u32);
    const out = try h.device.createBuffer(.{ .size = size, .usage = .{ .storage = true, .copy_src = true } });
    defer out.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{ .bufferEntry(0, src, 0, gpu.whole_size), .bufferEntry(1, out, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(groups, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out, size);
    defer alloc.free(bytes);
    const words = std.mem.bytesAsSlice(u32, bytes);
    for (0..groups) |g| {
        // The sum of 64 g + i over the workgroup's 64 invocations.
        const sum: u32 = @intCast(4096 * g + 2016);
        for (0..64) |i| {
            try std.testing.expectEqual(sum + @as(u32, @intCast(i)), words[g * 128 + i]);
            try std.testing.expectEqual(sum + 64 - @as(u32, @intCast(i)), words[g * 128 + 64 + i]);
        }
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: two-row matrices in a uniform buffer, read whole, by column and through an array (on the port's Vulkan 1.1 path, in the extended layout)" {
    // `WGZ_VK_FORCE_1_1=1 zig build test` runs this on the 1.1 path, whose device does not enable `uniformBufferStandardLayout`.
    // wgpu-native with WGSL: naga 29.0.3's SPIR-V back end panics on the shader (measured 2026-12-07: writer.rs:837, "no entry
    // found for key"), aborting the process. With SPIR-V naga takes the 1.1 words, and runs it.
    if (gpu.impl == .wgpu_native and @import("shader_abi").format == .wgsl) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.uniform_narrow_matrices });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    // Float k of the uniform is k: v 0-1, m 2-5, padding 6-7, a 8-23, k 24-29, f 30.
    var floats: [32]f32 = undefined;
    for (&floats, 0..) |*f, k| f.* = @floatFromInt(k);
    const ubo = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(floats)), .usage = .{ .uniform = true, .copy_dst = true } });
    defer ubo.deinit();
    h.queue.writeBuffer(ubo, 0, std.mem.sliceAsBytes(&floats));
    const size = 29 * @sizeOf(f32);
    const out = try h.device.createBuffer(.{ .size = size, .usage = .{ .storage = true, .copy_src = true } });
    defer out.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{ .bufferEntry(0, ubo, 0, gpu.whole_size), .bufferEntry(1, out, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out, size);
    defer alloc.free(bytes);
    for (std.mem.bytesAsSlice(f32, bytes), 0..) |v, k| try std.testing.expectEqual(@as(f32, @floatFromInt(if (k < 6) k else k + 2)), v);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// Dispatches the compute shader `code` (see `wgz_shaders.storage_*`) over an 8x8 storage texture of `format` bound with
/// `access`, `dispatches` times in one pass, and returns the readback.
fn storageTextureRun(h: *Headless, format: gpu.TextureFormat, access: gpu.StorageTextureAccess, dispatches: u32, code: gpu.ShaderCode) ![]u8 {
    const module = try h.device.createShaderModule(.{ .code = code });
    defer module.deinit();
    const bgl = try h.device.createBindGroupLayout(.{ .entries = &.{.storageTexture(0, .{ .compute = true }, access, format, .@"2d")} });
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
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    for (0..dispatches) |_| pass.dispatchWorkgroups(2, 2, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    return h.readTexture(alloc, tex);
}

test "compute: write an r32float storage texture" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const bytes = try storageTextureRun(&h, .r32_float, .write_only, 1, wgz_shaders.storage_r32float);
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
    const bytes = try storageTextureRun(&h, .r8_unorm, .write_only, 1, wgz_shaders.storage_r8unorm);
    defer alloc.free(bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqual(@as(u8, @intCast(x)), bytes[y * 8 + x]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: read and write an rgba8unorm storage texture, twice in one pass (needs texture-formats-tier2)" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.texture_formats_tier2} });
    defer h.deinit();
    if (!h.has(.texture_formats_tier2)) return error.SkipZigTest;
    const bytes = try storageTextureRun(&h, .rgba8_unorm, .read_write, 2, wgz_shaders.storage_rgba8unorm_rw);
    defer alloc.free(bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqualSlices(u8, &.{ @intCast(2 * x), @intCast(2 * y), 2, 2 }, bytes[(y * 8 + x) * 4 ..][0..4]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: write an r16unorm storage texture from a module that requires texture_formats_tier1" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.texture_formats_tier1} });
    defer h.deinit();
    if (!h.has(.texture_formats_tier1)) {
        return error.SkipZigTest;
    }
    const bytes = try storageTextureRun(&h, .r16_unorm, .write_only, 1, wgz_shaders.storage_r16unorm);
    defer alloc.free(bytes);
    const vals = std.mem.bytesAsSlice(u16, bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqual(@as(u16, @intCast((x + y * 8) * 1000)), vals[y * 8 + x]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: write a bgra8unorm storage texture, which stores blue first (needs bgra8_unorm_storage)" {
    // SPIR-V has no bgra8unorm image format, so the emitter writes `Unknown` and the StorageImageWriteWithoutFormat capability,
    // which naga 29.0.3's SPIR-V front end does not support (measured 2026-12-08: "unsupported capability
    // StorageImageWriteWithoutFormat"), and wgpu-native then aborts the process on the invalid module.
    if (gpu.impl == .wgpu_native and @import("shader_abi").format != .wgsl) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.bgra8_unorm_storage} });
    defer h.deinit();
    if (!h.has(.bgra8_unorm_storage)) return error.SkipZigTest;
    const bytes = try storageTextureRun(&h, .bgra8_unorm, .write_only, 1, wgz_shaders.storage_bgra8unorm);
    defer alloc.free(bytes);
    for (0..8) |y| for (0..8) |x|
        try std.testing.expectEqualSlices(u8, &.{ 7, @intCast(y), @intCast(x), 255 }, bytes[(y * 8 + x) * 4 ..][0..4]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "sampling: a linear sampler filters an r32float texture between its texels (needs float32_filterable)" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.float32_filterable} });
    defer h.deinit();
    if (!h.has(.float32_filterable)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.sample_row });
    defer module.deinit();
    const bgl = try h.device.createBindGroupLayout(.{ .entries = &.{
        .sampledTexture(0, .{ .compute = true }, .float, .@"2d"),
        .samplerBinding(1, .{ .compute = true }, .filtering),
        .storageBuffer(2, .{ .compute = true }, false),
    } });
    defer bgl.deinit();
    const layout = try h.device.createPipelineLayout(.{ .bind_group_layouts = &.{bgl} });
    defer layout.deinit();
    const pipe = try h.device.createComputePipeline(.{ .layout = layout, .module = module, .entry_point = "main" });
    defer pipe.deinit();
    // Two texels, 0 and 1: their centres are at u 0.25 and 0.75.
    const tex = try h.device.createTexture(.{ .size = .{ .width = 2, .height = 1 }, .format = .r32_float, .usage = .{ .texture_binding = true, .copy_dst = true } });
    defer tex.deinit();
    h.queue.writeTexture(.{ .texture = tex }, std.mem.sliceAsBytes(&[_]f32{ 0, 1 }), .{ .bytes_per_row = 8, .rows_per_image = 1 }, .{ .width = 2, .height = 1 });
    const view = try tex.createView(.{});
    defer view.deinit();
    const sampler = try h.device.createSampler(.{ .mag_filter = .linear, .min_filter = .linear });
    defer sampler.deinit();
    const out = try h.device.createBuffer(.{ .size = 16, .usage = .{ .storage = true, .copy_src = true } });
    defer out.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{ .view(0, view), .samplerEntry(1, sampler), .bufferEntry(2, out, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out, 16);
    defer alloc.free(bytes);
    // A nearest sampler would give 0, 0, 0 or 1, and 1.
    for ([_]f32{ 0, 0.25, 0.5, 1 }, std.mem.bytesAsSlice(f32, bytes)) |want, got| try std.testing.expectApproxEqAbs(want, got, 1.0 / 256.0);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "blending: an rgba32float target adds the fragment to what it holds, beyond 0 to 1 (needs float32_blendable)" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.float32_blendable} });
    defer h.deinit();
    if (!h.has(.float32_blendable)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.fill_wide });
    defer module.deinit();
    const add: gpu.BlendComponent = .{ .src_factor = .one, .dst_factor = .one };
    const blend: gpu.BlendState = .{ .color = add, .alpha = add };
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba32_float, .blend = &blend }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    defer pipe.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba32_float, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .r = 0.25, .g = 0.25, .b = 0.25, .a = 0.25 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const px = try h.readTexture(alloc, tex);
    defer alloc.free(px);
    const vals = std.mem.bytesAsSlice(f32, px);
    for (0..16) |i| {
        const got: [4]f32 = vals[i * 4 ..][0..4].*;
        try std.testing.expectEqualSlices(f32, &.{ 1.25, 3.25, -3.75, 6.25 }, &got);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "compute: immediates set before the pipeline and changed between dispatches reach each dispatch" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.immediates} });
    defer h.deinit();
    if (!h.has(.immediates)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.immediates_compute });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    var outs: [2]gpu.Buffer = undefined;
    var groups: [2]gpu.BindGroup = undefined;
    for (&outs, &groups) |*o, *g| {
        o.* = try h.device.createBuffer(.{ .size = 16, .usage = .{ .storage = true, .copy_src = true } });
        g.* = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, o.*, 0, gpu.whole_size)} });
    }
    defer for (outs, groups) |o, g| {
        g.deinit();
        o.deinit();
    };
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setImmediates(0, std.mem.asBytes(&[4]u32{ 1, 2, 3, 4 }));
    pass.setPipeline(pipe);
    pass.setBindGroup(0, groups[0]);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.setImmediates(4, std.mem.asBytes(&[1]u32{20}));
    pass.setImmediates(12, std.mem.asBytes(&[1]u32{40}));
    pass.setBindGroup(0, groups[1]);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    for (outs, [2][4]u32{ .{ 1, 2, 3, 4 }, .{ 1, 20, 3, 40 } }) |o, want| {
        const bytes = try h.readBuffer(alloc, o, 16);
        defer alloc.free(bytes);
        try std.testing.expectEqualSlices(u8, std.mem.asBytes(&want), bytes);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "immediates: setImmediates out of range, and a pipeline layout above 64 bytes, are validation errors" {
    if (!gpu.validates) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.immediates} });
    defer h.deinit();
    if (!h.has(.immediates)) return error.SkipZigTest;
    const layout = try h.device.createPipelineLayout(.{ .bind_group_layouts = &.{}, .immediate_size = gpu.max_immediate_size + 4 });
    layout.deinit();
    _ = h.device.poll(true);
    h.instance.processEvents();
    try std.testing.expectEqual(@as(usize, 1), h.error_count);
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setImmediates(gpu.max_immediate_size - 4, std.mem.asBytes(&[2]u32{ 1, 2 }));
    pass.end();
    pass.deinit();
    const cb = enc.finish() catch null;
    if (cb) |b| b.deinit();
    _ = h.device.poll(true);
    h.instance.processEvents();
    try std.testing.expectEqual(@as(usize, 2), h.error_count);
}

/// One draw of `index_points` into a 16 by 4 target: plain (`indexed` false) or indexed over indices 0 to 7, either the arguments
/// given (`args`, WebGPU's record) or, with `indirect`, the same record read from a buffer by `drawIndirect` or
/// `drawIndexedIndirect`. The pixels; caller frees them.
fn pointsDraw(h: *Headless, indexed: bool, indirect: bool, args: []const u32) ![]u8 {
    const tex = try h.device.createTexture(.{ .size = .{ .width = 16, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.index_points });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .primitive = .{ .topology = .point_list },
    });
    defer pipe.deinit();
    const indices = try h.device.createBuffer(.{ .size = 8 * 4, .usage = .{ .index = true, .copy_dst = true } });
    defer indices.deinit();
    h.queue.writeBuffer(indices, 0, std.mem.sliceAsBytes(&[8]u32{ 0, 1, 2, 3, 4, 5, 6, 7 }));
    const buf = try h.device.createBuffer(.{ .size = 8 + 20, .usage = .{ .indirect = true, .copy_dst = true } });
    defer buf.deinit();
    h.queue.writeBuffer(buf, 8, std.mem.sliceAsBytes(args));
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{})};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    // Eight indices bound: a record whose indices run past them draws nothing.
    pass.setIndexBuffer(indices, .uint32, 0, 8 * 4);
    if (indirect) {
        if (indexed) pass.drawIndexedIndirect(buf, 8) else pass.drawIndirect(buf, 8);
    } else if (indexed) {
        pass.drawIndexed(args[0], args[1], args[2], @bitCast(args[3]), args[4]);
    } else pass.draw(args[0], args[1], args[2], args[3]);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    return h.readTexture(alloc, tex);
}

/// The pixels of `pointsDraw` of `args`, with `drawIndirect` or `drawIndexedIndirect` and with the direct draw, which must be
/// equal; the indirect ones. Caller frees them.
fn sameAsDirect(h: *Headless, indexed: bool, args: []const u32) ![]u8 {
    const direct = try pointsDraw(h, indexed, false, args);
    defer alloc.free(direct);
    const got = try pointsDraw(h, indexed, true, args);
    errdefer alloc.free(got);
    try std.testing.expectEqualSlices(u8, direct, got);
    return got;
}

fn lit(px: []const u8, x: u32, y: u32) bool {
    return pixel(px, 16, x, y)[3] != 0;
}

test "indirect: drawIndirect and drawIndexedIndirect draw what the same direct draws draw" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.indirect_first_instance} });
    defer h.deinit();
    // Two vertices from 3, two instances; then indices 1 and 2 at base vertex 9.
    const plain = try sameAsDirect(&h, false, &.{ 2, 2, 3, 0 });
    defer alloc.free(plain);
    try std.testing.expectEqualSlices(u8, &.{ 3, 1, 0, 255 }, &pixel(plain, 16, 3, 1));
    try std.testing.expect(lit(plain, 4, 0) and !lit(plain, 5, 0) and !lit(plain, 3, 2));
    const indexed = try sameAsDirect(&h, true, &.{ 2, 1, 1, 9, 0 });
    defer alloc.free(indexed);
    try std.testing.expect(lit(indexed, 10, 0) and lit(indexed, 11, 0) and !lit(indexed, 9, 0) and !lit(indexed, 12, 0));
    if (h.has(.indirect_first_instance)) {
        const later = try sameAsDirect(&h, false, &.{ 1, 1, 6, 3 });
        defer alloc.free(later);
        try std.testing.expectEqualSlices(u8, &.{ 6, 3, 0, 255 }, &pixel(later, 16, 6, 3));
        const later_indexed = try sameAsDirect(&h, true, &.{ 1, 2, 0, 2, 2 });
        defer alloc.free(later_indexed);
        try std.testing.expect(lit(later_indexed, 2, 2) and lit(later_indexed, 2, 3));
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "indirect: a nonzero first instance draws nothing without indirect_first_instance, nor an indexed record past the indices bound" {
    // WebGPU's rule, which the port's pre-pass keeps (native-features.md, N6); wgpu-native's handling is its own.
    if (gpu.impl != .port) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    try std.testing.expect(!h.has(.indirect_first_instance));
    for ([_]struct { indexed: bool, args: []const u32 }{
        .{ .indexed = false, .args = &.{ 1, 1, 6, 3 } },
        .{ .indexed = true, .args = &.{ 1, 1, 0, 0, 2 } },
        // Nine indices of eight, then one index past them.
        .{ .indexed = true, .args = &.{ 9, 1, 0, 0, 0 } },
        .{ .indexed = true, .args = &.{ 1, 1, 8, 0, 0 } },
    }) |k| {
        const px = try pointsDraw(&h, k.indexed, true, k.args);
        defer alloc.free(px);
        for (0..4) |y| for (0..16) |x| try std.testing.expect(!lit(px, @intCast(x), @intCast(y)));
    }
    // The same records inside the rules draw.
    const px = try pointsDraw(&h, true, true, &.{ 8, 1, 0, 0, 0 });
    defer alloc.free(px);
    try std.testing.expect(lit(px, 7, 0));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "indirect: the arguments a dispatch writes are what a draw after it in the encoder reads" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 16, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const points = try h.device.createShaderModule(.{ .code = wgz_shaders.index_points });
    defer points.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const draw = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = points, .entry_point = "vs" },
        .fragment = .{ .module = points, .entry_point = "fs", .targets = &targets },
        .primitive = .{ .topology = .point_list },
    });
    defer draw.deinit();
    const writer = try h.device.createShaderModule(.{ .code = wgz_shaders.indirect_args });
    defer writer.deinit();
    const write = try h.device.createComputePipeline(.{ .module = writer, .entry_point = "main" });
    defer write.deinit();
    const args = try h.device.createBuffer(.{ .size = 16, .usage = .{ .indirect = true, .storage = true } });
    defer args.deinit();
    const bgl = write.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, args, 0, gpu.whole_size)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const cp = try enc.beginComputePass(.{});
    cp.setPipeline(write);
    cp.setBindGroup(0, group);
    cp.dispatchWorkgroups(1, 1, 1);
    cp.end();
    cp.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{})};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(draw);
    pass.drawIndirect(args, 0);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const px = try h.readTexture(alloc, tex);
    defer alloc.free(px);
    // Vertices 5 and 6 of instance 0.
    try std.testing.expect(lit(px, 5, 0) and lit(px, 6, 0) and !lit(px, 4, 0) and !lit(px, 7, 0));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// The records of the multi-draw tests, from byte 8 of their buffer: three plain draws (one from instance 1), then two indexed.
const multi_plain = [_]u32{ 2, 1, 3, 0, 1, 2, 6, 1, 1, 1, 9, 0 };
const multi_indexed = [_]u32{ 2, 1, 1, 9, 0, 1, 1, 0, 2, 2 };

/// How `multiPoints` draws `multi_plain` and `multi_indexed`: one draw at a time, or each list in one multi-draw, plain, or with a
/// count word in another buffer that says `count`.
const MultiMode = union(enum) { direct, multi, counted: u32 };

/// The pixels of `index_points` drawn with `multi_plain` and then `multi_indexed`, as `mode` says. Caller frees them.
fn multiPoints(h: *Headless, mode: MultiMode) ![]u8 {
    const tex = try h.device.createTexture(.{ .size = .{ .width = 16, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.index_points });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .primitive = .{ .topology = .point_list },
    });
    defer pipe.deinit();
    const indices = try h.device.createBuffer(.{ .size = 8 * 4, .usage = .{ .index = true, .copy_dst = true } });
    defer indices.deinit();
    h.queue.writeBuffer(indices, 0, std.mem.sliceAsBytes(&[8]u32{ 0, 1, 2, 3, 4, 5, 6, 7 }));
    const plain = try h.device.createBuffer(.{ .size = 8 + @sizeOf(@TypeOf(multi_plain)), .usage = .{ .indirect = true, .copy_dst = true } });
    defer plain.deinit();
    h.queue.writeBuffer(plain, 8, std.mem.asBytes(&multi_plain));
    const indexed = try h.device.createBuffer(.{ .size = 8 + @sizeOf(@TypeOf(multi_indexed)), .usage = .{ .indirect = true, .copy_dst = true } });
    defer indexed.deinit();
    h.queue.writeBuffer(indexed, 8, std.mem.asBytes(&multi_indexed));
    const counts = try h.device.createBuffer(.{ .size = 8, .usage = .{ .indirect = true, .copy_dst = true } });
    defer counts.deinit();
    h.queue.writeBuffer(counts, 4, std.mem.asBytes(&@as(u32, if (mode == .counted) mode.counted else 0)));
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{})};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    pass.setIndexBuffer(indices, .uint32, 0, 8 * 4);
    switch (mode) {
        .direct => {
            for (0..3) |k| {
                const a = multi_plain[k * 4 ..][0..4];
                pass.draw(a[0], a[1], a[2], a[3]);
            }
            for (0..2) |k| {
                const a = multi_indexed[k * 5 ..][0..5];
                pass.drawIndexed(a[0], a[1], a[2], @bitCast(a[3]), a[4]);
            }
        },
        .multi => {
            pass.multiDrawIndirect(plain, 8, 3);
            pass.multiDrawIndexedIndirect(indexed, 8, 2);
        },
        .counted => {
            pass.multiDrawIndirectCount(plain, 8, counts, 4, 3);
            pass.multiDrawIndexedIndirectCount(indexed, 8, counts, 4, 2);
        },
    }
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    return h.readTexture(alloc, tex);
}

test "multi-draw: one call draws what its draws made one at a time draw, and a Count form as many as its count says, at most its most" {
    if (gpu.impl != .port) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{ .multi_draw_indirect, .multi_draw_indirect_count, .indirect_first_instance } });
    defer h.deinit();
    if (!h.has(.multi_draw_indirect_count) or !h.has(.indirect_first_instance)) return error.SkipZigTest;
    try std.testing.expect(h.device.nativeLimits().max_multi_draw_count >= 65535);
    const direct = try multiPoints(&h, .direct);
    defer alloc.free(direct);
    const one_call = try multiPoints(&h, .multi);
    defer alloc.free(one_call);
    try std.testing.expectEqualSlices(u8, direct, one_call);
    // Every draw landed: (4, 0), (6, 2) of instance 2, (9, 0), indices 1 and 2 at base 9, index 0 at base 2 of instance 2.
    for ([_][2]u32{ .{ 4, 0 }, .{ 6, 2 }, .{ 9, 0 }, .{ 10, 0 }, .{ 11, 0 }, .{ 2, 2 } }) |at| try std.testing.expect(lit(direct, at[0], at[1]));
    // A count of 5 draws the most, 3 and 2; a count of 1 the first of each.
    const counted_all = try multiPoints(&h, .{ .counted = 5 });
    defer alloc.free(counted_all);
    try std.testing.expectEqualSlices(u8, direct, counted_all);
    const counted_one = try multiPoints(&h, .{ .counted = 1 });
    defer alloc.free(counted_one);
    try std.testing.expect(lit(counted_one, 4, 0) and !lit(counted_one, 6, 2) and !lit(counted_one, 9, 0));
    try std.testing.expect(lit(counted_one, 10, 0) and !lit(counted_one, 2, 2));
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "multi-draw: nativeLimits is zero on a device without the feature" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    try std.testing.expectEqual(@as(u32, 0), h.device.nativeLimits().max_multi_draw_count);
}

/// What `dispatch_size` wrote dispatched indirectly with the counts at word 1 of `counts` (12 words read back). Caller frees it.
fn dispatchedIndirectly(h: *Headless, counts: [3]u32) ![]u32 {
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.dispatch_size });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const out = try h.device.createBuffer(.{ .size = 12 * 4, .usage = .{ .storage = true, .copy_src = true } });
    defer out.deinit();
    const args = try h.device.createBuffer(.{ .size = 16, .usage = .{ .indirect = true, .copy_dst = true } });
    defer args.deinit();
    h.queue.writeBuffer(args, 4, std.mem.asBytes(&counts));
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, out, 0, gpu.whole_size)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroupsIndirect(args, 4);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out, 12 * 4);
    defer alloc.free(bytes);
    const words = try alloc.alloc(u32, 12);
    @memcpy(std.mem.sliceAsBytes(words), bytes);
    return words;
}

test "indirect: dispatchWorkgroupsIndirect runs the counts it reads, num_workgroups included" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const w = try dispatchedIndirectly(&h, .{ 2, 3, 1 });
    defer alloc.free(w);
    try std.testing.expectEqualSlices(u32, &.{ 2, 3, 1 }, w[0..3]);
    try std.testing.expectEqualSlices(u32, &.{ 1, 1, 1, 1, 1, 1, 0, 0 }, w[4..12]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "indirect: a count above maxComputeWorkgroupsPerDimension dispatches nothing" {
    // WebGPU's rule, which the port's pre-pass keeps (native-features.md, N6); wgpu-native's handling is its own.
    if (gpu.impl != .port) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const w = try dispatchedIndirectly(&h, .{ 1, 70000, 1 });
    defer alloc.free(w);
    try std.testing.expectEqualSlices(u32, &@as([12]u32, @splat(0)), w);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// Errors a bind group layout with one read-write `rgba8unorm` storage texture reports on a device made with `features`.
fn readWriteRgba8Errors(features: []const gpu.Feature) !?usize {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = features });
    defer h.deinit();
    for (features) |f| if (!h.has(f)) return null;
    const bgl = try h.device.createBindGroupLayout(.{ .entries = &.{.storageTexture(0, .{ .compute = true }, .read_write, .rgba8_unorm, .@"2d")} });
    bgl.deinit();
    _ = h.device.poll(true);
    h.instance.processEvents();
    return h.error_count;
}

test "storage textures: read-write rgba8unorm is refused without texture-formats-tier2 and accepted with it" {
    if (!gpu.validates) return error.SkipZigTest;
    try std.testing.expectEqual(@as(?usize, 1), try readWriteRgba8Errors(&.{}));
    const with = try readWriteRgba8Errors(&.{.texture_formats_tier2}) orelse return error.SkipZigTest;
    try std.testing.expectEqual(@as(usize, 0), with);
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
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.tri });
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
    var untimed: u32 = 0;
    const start_ns = sync.nowNs();
    while (got == null and frames < 50) : (frames += 1) {
        if (!try timedFrame(&h, &timer, t.view, t.pipe, 3)) untimed += 1;
        _ = h.device.poll(true);
        got = timer.collect();
    }
    // On lavapipe the GPU is a CPU thread, so a pass preempted under load reads arbitrarily long in wall time. What the API
    // guarantees is that an interval lies inside the host's submit-to-collect window (same monotonic clock), so that window,
    // not a fixed span, bounds it; a wrong tick period or an unsigned wrap lands far above it.
    const window_ns: u64 = @intCast(sync.nowNs() - start_ns);
    const slack_ns = std.time.ns_per_ms;
    errdefer std.debug.print("gpu timer: frames={d} untimed={d} pending={}\n", .{ frames, untimed, timer.pending() });
    const r = got orelse return error.NoTimingResult;
    try std.testing.expectEqual(@as(u32, 3), r.count);
    try std.testing.expectEqualSlices(u8, &.{ 10, 11, 12 }, r.tags[0..3]);
    var total: u64 = 0;
    for (r.ns[0..r.count], 0..) |ns, i| {
        errdefer std.debug.print("gpu timer: interval {d} took {d} ns (host window {d} ns)\n", .{ i, ns, window_ns });
        try std.testing.expect(ns < window_ns + slack_ns);
        total += ns;
    }
    errdefer std.debug.print("gpu timer: total {d} ns\n", .{total});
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
    // Collecting frees every ready slot, so the next frame is timed again whatever the load.
    try std.testing.expect(try timedFrame(&h, &timer, t.view, t.pipe, 1));
    _ = h.device.poll(true);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// Polls until the timer has a result, at most 50 polls.
fn collectTiming(h: *Headless, timer: *GpuTimer) !GpuTimer.Result {
    for (0..50) |_| {
        _ = h.device.poll(true);
        if (timer.collect()) |r| return r;
    }
    return error.NoTimingResult;
}

test "gpu timer: two scopes inside one render pass give two intervals whose sum is at most the pass's" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{ .timestamp_query, .timestamp_query_inside_passes } });
    defer h.deinit();
    if (!h.has(.timestamp_query_inside_passes)) return error.SkipZigTest;
    var timer: GpuTimer = undefined;
    try std.testing.expect(try timer.init(h.device, h.queue));
    defer timer.deinit();
    try std.testing.expect(timer.insidePasses());
    const t = try timerTarget(&h);
    defer {
        t.pipe.deinit();
        t.module.deinit();
        t.view.deinit();
        t.tex.deinit();
    }
    try std.testing.expect(timer.beginFrame());
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(t.view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .timestamp_writes = timer.nextInterval(1) });
    pass.setPipeline(t.pipe);
    for ([_]u8{ 2, 3 }) |tag| {
        const s = timer.scope(pass, tag) orelse return error.NoScope;
        pass.draw(3, 1, 0, 0);
        s.end(pass);
    }
    pass.end();
    pass.deinit();
    timer.endFrame(enc);
    const cb = try enc.finish();
    defer cb.deinit();
    h.queue.submit(&.{cb});
    timer.submitted();
    const r = try collectTiming(&h, &timer);
    try std.testing.expectEqual(@as(u32, 3), r.count);
    try std.testing.expectEqualSlices(u8, &.{ 1, 2, 3 }, r.tags[0..3]);
    errdefer std.debug.print("gpu timer: pass {d} ns, scopes {d} and {d} ns\n", .{ r.ns[0], r.ns[1], r.ns[2] });
    try std.testing.expect(r.ns[1] + r.ns[2] <= r.ns[0]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "gpu timer: without timestamp_query_inside_passes a scope is null and passes are timed as before" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    var timer: GpuTimer = undefined;
    try std.testing.expect(try timer.init(h.device, h.queue));
    defer timer.deinit();
    try std.testing.expect(!timer.insidePasses());
    const t = try timerTarget(&h);
    defer {
        t.pipe.deinit();
        t.module.deinit();
        t.view.deinit();
        t.tex.deinit();
    }
    try std.testing.expect(timer.beginFrame());
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    for (0..2) |i| {
        const attachments = [_]gpu.RenderPassColorAttachment{.clear(t.view, .{ .a = 1 })};
        const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .timestamp_writes = timer.nextInterval(@intCast(i)) });
        try std.testing.expect(timer.scope(pass, 9) == null);
        pass.setPipeline(t.pipe);
        pass.draw(3, 1, 0, 0);
        pass.end();
        pass.deinit();
    }
    timer.endFrame(enc);
    const cb = try enc.finish();
    defer cb.deinit();
    h.queue.submit(&.{cb});
    timer.submitted();
    const r = try collectTiming(&h, &timer);
    try std.testing.expectEqual(@as(u32, 2), r.count);
    try std.testing.expectEqualSlices(u8, &.{ 0, 1 }, r.tags[0..2]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "writeTimestamp in a build that can never have timestamp_query_inside_passes records nothing and raises no error" {
    if (comptime gpu.Feature.timestamp_query_inside_passes.possible()) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    const qs = try h.device.createQuerySet(.{ .type = .timestamp, .count = 2 });
    defer qs.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.writeTimestamp(qs, 0);
    pass.end();
    pass.deinit();
    const cpass = try enc.beginComputePass(.{});
    cpass.writeTimestamp(qs, 1);
    cpass.end();
    cpass.deinit();
    try h.submitAndWait(enc);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "setImmediates and the multi-draws in a build that can never have their features set and draw nothing and raise no error" {
    if (comptime gpu.Feature.immediates.possible() or gpu.Feature.multi_draw_indirect.possible() or gpu.Feature.multi_draw_indirect_count.possible()) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const args = try h.device.createBuffer(.{ .size = 64, .usage = .{ .indirect = true } });
    defer args.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setImmediates(0, std.mem.asBytes(&[1]u32{1}));
    pass.multiDrawIndirect(args, 0, 2);
    pass.multiDrawIndexedIndirect(args, 0, 2);
    pass.multiDrawIndirectCount(args, 0, args, 60, 2);
    pass.multiDrawIndexedIndirectCount(args, 0, args, 60, 2);
    pass.end();
    pass.deinit();
    const cpass = try enc.beginComputePass(.{});
    cpass.setImmediates(0, std.mem.asBytes(&[1]u32{1}));
    cpass.end();
    cpass.deinit();
    try h.submitAndWait(enc);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "timing check: a compute pass's interval is nonzero and at most its frame's" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    if (!h.has(.timestamp_query)) return error.SkipZigTest;
    var run: timing_check.ComputeTiming = undefined;
    try run.start(h.device, h.queue, null);
    defer run.deinit();
    var polls: u32 = 0;
    const v = while (polls < 100) : (polls += 1) {
        _ = h.device.poll(true);
        if (run.result()) |v| break v;
    } else return error.NoTimingResult;
    errdefer std.debug.print("timing check: compute {d} ns, frame {d} ns\n", .{ v.compute_ns, v.frame_ns });
    try std.testing.expect(v.ok());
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

test "hasFeature of a feature this build cannot have is comptime false, with no call into webgpu.h" {
    // Runtime handles no implementation could dereference: the answer is comptime-known all the same, and a call would fault.
    var bogus: usize = 0x10;
    _ = &bogus;
    const dev: gpu.Device = .{ .handle = @ptrFromInt(bogus) };
    const adapter: gpu.Adapter = .{ .handle = @ptrFromInt(bogus) };
    var impossible: usize = 0;
    inline for (comptime std.enums.values(gpu.Feature)) |f| {
        if (comptime !f.possible()) {
            const on_device = dev.hasFeature(f);
            const on_adapter = adapter.hasFeature(f);
            comptime std.debug.assert(!on_device and !on_adapter);
            impossible += 1;
        }
    }
    if (gpu.impl == .port) try std.testing.expectEqual(@as(usize, 0), impossible) else try std.testing.expect(impossible > 0);
}

test "features() is the set hasFeature answers, on the adapter and the device" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.timestamp_query} });
    defer h.deinit();
    const a = h.adapter.features();
    const d = h.device.features();
    for (std.enums.values(gpu.Feature)) |f| {
        try std.testing.expectEqual(h.adapter.hasFeature(f), a.contains(f));
        try std.testing.expectEqual(h.device.hasFeature(f), d.contains(f));
        if (d.contains(f)) try std.testing.expect(a.contains(f));
    }
    try std.testing.expectEqual(h.has(.timestamp_query), d.contains(.timestamp_query));
}

test "requestDevice drops an optional native feature the adapter lacks and fails on a required one" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    // Two native features this adapter lacks: every one on wgpu-native, which reports none of them, and on the port those a device
    // leaves out (the Android emulator has no `binding_arrays`). With none lacking, as on the port's desktop devices, there is nothing
    // to drop.
    var lacking: [2]gpu.Feature = undefined;
    var n: usize = 0;
    for (std.enums.values(gpu.Feature)) |f| {
        if (f.tier() == .native and !h.adapter.hasFeature(f) and n < lacking.len) {
            lacking[n] = f;
            n += 1;
        }
    }
    if (n == 0) return error.SkipZigTest;
    const dev = try h.adapter.requestDevice(h.instance, .{ .optional_features = lacking[0..n] });
    defer dev.deinit();
    for (lacking[0..n]) |f| try std.testing.expect(!dev.hasFeature(f) and !dev.features().contains(f));
    for (lacking[0..n]) |f| try std.testing.expectError(error.NoDevice, h.adapter.requestDevice(h.instance, .{ .required_features = &.{f} }));
}

test "createShaderModule refuses unavailable code and a requirement the device lacks, before calling in" {
    var bogus: usize = 0x10;
    _ = &bogus;
    const nowhere: gpu.Device = .{ .handle = @ptrFromInt(bogus) };
    try std.testing.expectError(error.MissingFeature, nowhere.createShaderModule(.{ .code = .unavailable }));

    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const lacking = for (std.enums.values(gpu.Feature)) |f| {
        if (!h.device.hasFeature(f)) break f;
    } else return error.SkipZigTest;
    var code = wgz_shaders.acid_compute;
    code.requires = .initOne(lacking);
    const before = gpu.fault.created();
    try std.testing.expectError(error.MissingFeature, h.device.createShaderModule(.{ .code = code }));
    try std.testing.expectEqual(before, gpu.fault.created());
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
    // The same code without the requirement is fine.
    code.requires = .empty;
    const module = try h.device.createShaderModule(.{ .code = code });
    module.deinit();
}

test "binding arrays: elements a group binds are read at their index, an unbound one reads zero, an index past the array reads the last" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.binding_arrays} });
    defer h.deinit();
    if (!h.has(.binding_arrays)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.binding_array_read });
    defer module.deinit();
    const layout = try h.device.createBindGroupLayout(.{ .entries = &.{
        .sampledTextureArray(0, .{ .compute = true }, .float, .@"2d", 4),
        .samplerArray(4, .{ .compute = true }, .filtering, 2),
        .storageBuffer(6, .{ .compute = true }, false),
    } });
    defer layout.deinit();
    const pl = try h.device.createPipelineLayout(.{ .bind_group_layouts = &.{layout} });
    defer pl.deinit();
    const pipe = try h.device.createComputePipeline(.{ .layout = pl, .module = module, .entry_point = "main" });
    defer pipe.deinit();
    // Elements 0 and 2 bound, 1 and 3 not; sampler 0 bound, sampler 1 the default one.
    var textures: [2]gpu.Texture = undefined;
    var views: [2]gpu.TextureView = undefined;
    const colors = [2][4]u8{ .{ 255, 0, 0, 255 }, .{ 0, 51, 255, 102 } };
    for (&textures, &views, colors) |*tex, *v, color| {
        tex.* = try h.device.createTexture(.{ .size = .{ .width = 1, .height = 1 }, .format = .rgba8_unorm, .usage = .{ .texture_binding = true, .copy_dst = true } });
        h.queue.writeTexture(.{ .texture = tex.* }, &color, .{ .bytes_per_row = 256, .rows_per_image = 1 }, .{ .width = 1, .height = 1 });
        v.* = try tex.createView(.{});
    }
    defer for (textures, views) |tex, v| {
        v.deinit();
        tex.deinit();
    };
    const smp = try h.device.createSampler(.{});
    defer smp.deinit();
    const out = try h.device.createBuffer(.{ .size = 12 * 16, .usage = .{ .storage = true, .copy_src = true } });
    defer out.deinit();
    const group = try h.device.createBindGroup(.{ .layout = layout, .entries = &.{ .view(0, views[0]), .view(2, views[1]), .samplerEntry(4, smp), .bufferEntry(6, out, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out, 12 * 16);
    defer alloc.free(bytes);
    const got = std.mem.bytesAsSlice([4]f32, bytes);
    const red: [4]f32 = .{ 1, 0, 0, 1 };
    const blue: [4]f32 = .{ 0, 0.2, 1, 0.4 };
    const zero: [4]f32 = @splat(0);
    // Loaded, then sampled; invocations 4 and 5 read element 3, which is unbound.
    for ([12][4]f32{ red, zero, blue, zero, zero, zero, red, zero, blue, zero, zero, zero }, got) |want, have| {
        for (want, have) |w, x| try std.testing.expectApproxEqAbs(w, x, 1.0 / 512.0);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "shader-f16: f16 read from a storage buffer, computed with, converted to and from f32 and an integer, and written back" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.shader_f16} });
    defer h.deinit();
    if (!h.has(.shader_f16)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.f16_compute });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    // `In`: a at 0, b at 8, s at 12, 16 bytes apart.
    const In = extern struct { a: [4]f16, b: [2]f16, s: f16, pad: f16 = 0 };
    const input = [2]In{
        .{ .a = .{ 1, 2, 3, 4 }, .b = .{ 0.5, 4 }, .s = 2 },
        .{ .a = .{ -1.5, 0.25, 8, 100 }, .b = .{ 2.25, 9 }, .s = 0.5 },
    };
    const in_buf = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(input)), .usage = .{ .storage = true, .copy_dst = true } });
    defer in_buf.deinit();
    h.queue.writeBuffer(in_buf, 0, std.mem.sliceAsBytes(&input));
    // `Out`: h at 0, f at 16, 32 bytes apart.
    const Out = extern struct { h: [4]f16, pad: [4]f16, f: [4]f32 };
    const out_buf = try h.device.createBuffer(.{ .size = 2 * @sizeOf(Out), .usage = .{ .storage = true, .copy_src = true } });
    defer out_buf.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{ .bufferEntry(0, in_buf, 0, gpu.whole_size), .bufferEntry(1, out_buf, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out_buf, 2 * @sizeOf(Out));
    defer alloc.free(bytes);
    var got: [2]Out = undefined;
    @memcpy(std.mem.asBytes(&got), bytes);
    // h: (2.5, 8, 5.5, 4) and (1.5, 9.125, 1.75, 41); scale 6 and 1.5. The square roots within f16's precision, the rest exact.
    const want_h = [2][4]f32{ .{ std.math.sqrt1_2, 2, 6, 6 }, .{ 1.5, 3, 1.75, 41 } };
    const want_f = [2][4]f32{ .{ 2.5, 8, 5.5, 4 }, .{ 1.5, 9.125, 1.75, 41.25 } };
    for (got, want_h, want_f) |o, wh, wf| {
        for (o.h, wh) |x, w| try std.testing.expectApproxEqRel(w, @as(f32, x), 1.0 / 1024.0);
        try std.testing.expectEqualSlices(f32, &wf, &o.f);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "shader-f16: f16 vertex inputs from float32x2 and float16x2 attributes, and f16 between the stages" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.shader_f16} });
    defer h.deinit();
    if (!h.has(.shader_f16)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.f16_locations });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    // A triangle past the target's corners; the attribute at location 1 holds the same pair at each corner.
    const corners = [3][2]f32{ .{ -1, -1 }, .{ 3, -1 }, .{ -1, 3 } };
    const half_corners = [3][2]f16{ .{ -1, -1 }, .{ 3, -1 }, .{ -1, 3 } };
    const c32 = [2]f32{ 0.2, 0.4 };
    const c16 = [2]f16{ 0.2, 0.4 };
    inline for (.{ .{ gpu.VertexFormat.float32x2, 8, corners, c32 }, .{ gpu.VertexFormat.float16x2, 4, half_corners, c16 } }) |row| {
        const format, const size, const positions, const color = row;
        const vertices: [3]extern struct { p: @TypeOf(positions[0]), c: @TypeOf(color) } = .{ .{ .p = positions[0], .c = color }, .{ .p = positions[1], .c = color }, .{ .p = positions[2], .c = color } };
        const vb = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(vertices)), .usage = .{ .vertex = true, .copy_dst = true } });
        defer vb.deinit();
        h.queue.writeBuffer(vb, 0, std.mem.sliceAsBytes(&vertices));
        const attrs = [_]gpu.VertexAttribute{ .{ .format = format, .offset = 0, .shader_location = 0 }, .{ .format = format, .offset = size, .shader_location = 1 } };
        const vbufs = [_]gpu.VertexBufferLayout{.init(2 * size, .vertex, &attrs)};
        const pipe = try h.device.createRenderPipeline(.{
            .vertex = .{ .module = module, .entry_point = "vs", .buffers = &vbufs },
            .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        });
        defer pipe.deinit();
        const tex = try h.device.createTexture(.{ .size = .{ .width = 8, .height = 8 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true } });
        defer tex.deinit();
        const view = try tex.createView(.{});
        defer view.deinit();
        const enc = try h.device.createCommandEncoder(null);
        defer enc.deinit();
        const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{})};
        const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
        pass.setPipeline(pipe);
        pass.setVertexBuffer(0, vb, 0, gpu.whole_size);
        pass.draw(3, 1, 0, 0);
        pass.end();
        pass.deinit();
        try h.submitAndWait(enc);
        const px = try h.readTexture(alloc, tex);
        defer alloc.free(px);
        for ([_][2]u32{ .{ 0, 0 }, .{ 4, 4 }, .{ 7, 7 } }) |at|
            try std.testing.expectEqualSlices(u8, &.{ 51, 153, 204, 255 }, &pixel(px, 8, at[0], at[1]));
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "subgroups: a reduction, the scans, the vote, the ballot, a broadcast, the shuffles and a quad swap over the subgroups of a workgroup" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.subgroups} });
    defer h.deinit();
    if (!h.has(.subgroups)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.subgroup_compute });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const Out = extern struct { sid: u32, ss: u32, sum: u32, inclusive: u32, exclusive: u32, largest: u32, first: u32, xor1: u32, up1: u32, down1: u32, ballot: u32, all: u32, elect: u32, quad_x: u32 };
    const out_buf = try h.device.createBuffer(.{ .size = 64 * @sizeOf(Out), .usage = .{ .storage = true, .copy_src = true } });
    defer out_buf.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, out_buf, 0, gpu.whole_size)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out_buf, 64 * @sizeOf(Out));
    defer alloc.free(bytes);
    var got: [64]Out = undefined;
    @memcpy(std.mem.asBytes(&got), bytes);
    // The size is the subgroup's, and the workgroup is split into subgroups of consecutive lanes (WebGPU says no more). A size the
    // 64 invocations do not fill leaves subgroups with inactive lanes, which this test does not model.
    const size = got[0].ss;
    // A size of 0 means the built-in is broken (the feature is reported), which is a failure and no reason to skip.
    try std.testing.expect(size != 0);
    if (64 % size != 0 or size > 64) return error.SkipZigTest;
    for (got, 0..) |o, i| {
        const lane: u32 = o.sid;
        try std.testing.expectEqual(size, o.ss);
        try std.testing.expectEqual(@as(u32, @intCast(i)) % size, lane);
        const base: u32 = @as(u32, @intCast(i)) - lane;
        var sum: u32 = 0;
        var before: u32 = 0;
        for (0..size) |k| {
            sum += base + @as(u32, @intCast(k)) + 1;
            if (k < lane) before += base + @as(u32, @intCast(k)) + 1;
        }
        try std.testing.expectEqual(sum, o.sum);
        try std.testing.expectEqual(lane + 1, o.inclusive);
        try std.testing.expectEqual(before, o.exclusive);
        try std.testing.expectEqual(base + size - 1, o.largest);
        try std.testing.expectEqual(base, o.first);
        try std.testing.expectEqual(base + (lane ^ 1), o.xor1);
        if (lane > 0) try std.testing.expectEqual(@as(u32, @intCast(i)) - 1, o.up1);
        if (lane + 1 < size) try std.testing.expectEqual(@as(u32, @intCast(i)) + 1, o.down1);
        // Even lanes below 32: the ballot's first word.
        var even: u32 = 0;
        for (0..@min(size, 32)) |k| {
            if (k % 2 == 0) even |= @as(u32, 1) << @intCast(k);
        }
        try std.testing.expectEqual(even, o.ballot);
        try std.testing.expectEqual(@as(u32, 1), o.all);
        try std.testing.expectEqual(@as(u32, @intFromBool(lane == 0)), o.elect);
        // A quad is four consecutive lanes (in a one-dimensional workgroup): the partner across x is the neighbour.
        if (size >= 4) try std.testing.expectEqual(@as(u32, @intCast(i)) ^ 1, o.quad_x);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

/// Runs `code`'s `main` over two workgroups of one storage buffer holding `start`, and gives the buffer back.
fn runAtomics(h: *Headless, comptime T: type, code: gpu.ShaderCode, start: T) !T {
    const module = try h.device.createShaderModule(.{ .code = code });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const buf = try h.device.createBuffer(.{ .size = @sizeOf(T), .usage = .{ .storage = true, .copy_dst = true, .copy_src = true } });
    defer buf.deinit();
    h.queue.writeBuffer(buf, 0, std.mem.asBytes(&start));
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(2, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, buf, @sizeOf(T));
    defer alloc.free(bytes);
    var got: T = undefined;
    @memcpy(std.mem.asBytes(&got), bytes);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
    return got;
}

test "atomics: every atomic function on storage memory, from 128 invocations of two workgroups" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    // The words in the order of the shader's `R`: each starts at the identity of its operation.
    const R = extern struct { add: u32, sub: u32, umax: u32, umin: u32, or_: u32, xor: u32, and_: u32, smax: i32, smin: i32, xchg: u32, stored: u32 };
    const start = R{ .add = 0, .sub = 1000, .umax = 0, .umin = 0xffff_ffff, .or_ = 0, .xor = 0, .and_ = 0xffff_ffff, .smax = std.math.minInt(i32), .smin = std.math.maxInt(i32), .xchg = 0xffff_ffff, .stored = 0 };
    const got = try runAtomics(&h, R, wgz_shaders.atomics_storage, start);
    try std.testing.expectEqual(@as(u32, 128), got.add);
    try std.testing.expectEqual(@as(u32, 1000 - 128), got.sub);
    try std.testing.expectEqual(@as(u32, 127), got.umax);
    try std.testing.expectEqual(@as(u32, 5), got.umin);
    try std.testing.expectEqual(@as(u32, 0xffff_ffff), got.or_);
    // 0 ^ 1 ^ ... ^ 127 is 0, and every bit of the mask is cleared by some invocation.
    try std.testing.expectEqual(@as(u32, 0), got.xor);
    try std.testing.expectEqual(@as(u32, 0), got.and_);
    try std.testing.expectEqual(@as(i32, 63), got.smax);
    try std.testing.expectEqual(@as(i32, -64), got.smin);
    try std.testing.expect(got.xchg < 128);
    try std.testing.expectEqual(@as(u32, 7), got.stored);
}

test "atomics: one of 128 invocations wins a compare-exchange and leaves its number plus one" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    // naga's SPIR-V front end panics on the instruction's result (`Expression is not cached`), so wgpu-native takes this one as WGSL.
    if (gpu.impl == .wgpu_native and @import("shader_abi").format != .wgsl) return error.SkipZigTest;
    const R = extern struct { slot: u32, winners: u32 };
    const got = try runAtomics(&h, R, wgz_shaders.atomics_compare_exchange, .{ .slot = 0, .winners = 0 });
    try std.testing.expectEqual(@as(u32, 1), got.winners);
    try std.testing.expect(got.slot >= 1 and got.slot <= 128);
}

/// Whether a workgroup atomic misbehaves on this device: wgpu-native on lavapipe (Mesa 25.0.7) does not zero a workgroup variable
/// that is used atomically (the port zeroes it by code, `spirv/emit.zig`).
fn lavapipeWorkgroupAtomics(h: *const Headless) bool {
    return gpu.impl != .port and h.info.backend == .vulkan and std.mem.indexOf(u8, h.info.name(), "llvmpipe") != null;
}

test "atomics: a workgroup atomic starts at zero, takes 64 adds and is read by atomicLoad after a barrier" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    if (lavapipeWorkgroupAtomics(&h)) return error.SkipZigTest;
    // Each workgroup's first invocation adds its 64 times 2.
    try std.testing.expectEqual(@as(u32, 256), try runAtomics(&h, u32, wgz_shaders.atomics_workgroup, 0));
}

test "atomics: fragments that discard apply none (`WGZ_VK_FORCE_1_1=1 zig build test` runs this on the Vulkan 1.1 path)" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const size = 8;
    const tex = try h.device.createTexture(.{ .size = .{ .width = size, .height = size }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.discard_atomics });
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try h.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
    });
    defer pipe.deinit();
    const buf = try h.device.createBuffer(.{ .size = 16, .usage = .{ .storage = true, .copy_dst = true, .copy_src = true } });
    defer buf.deinit();
    h.queue.writeBuffer(buf, 0, std.mem.sliceAsBytes(&[4]u32{ 0, 0, 0, 0 }));
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
    const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments });
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, buf, 16);
    defer alloc.free(bytes);
    const got = std.mem.bytesAsSlice(u32, bytes);
    // Half of the 64 fragments (the even columns) run on; the odd columns' atomics would have added to the count, set bit 1,
    // and raised the largest `atomicAdd` result.
    try std.testing.expectEqual(@as(u32, size * size / 2), got[0]);
    try std.testing.expectEqual(@as(u32, 1), got[1]);
    try std.testing.expectEqual(@as(u32, 9), got[2]);
    try std.testing.expectEqual(@as(u32, size * size / 2), got[3]);
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "atomics: workgroupUniformLoad of a workgroup atomic gives every invocation the sum" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    if (lavapipeWorkgroupAtomics(&h)) return error.SkipZigTest;
    try std.testing.expectEqual(@as(u32, 2 * 64 * 3), try runAtomics(&h, u32, wgz_shaders.atomics_uniform_load, 0));
}

test "shader-int64: 64-bit integers read from a storage buffer and a uniform buffer, computed with, converted and written back" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{.shader_int64} });
    defer h.deinit();
    if (!h.has(.shader_int64)) return error.SkipZigTest;
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.int64_compute });
    defer module.deinit();
    const pipe = try h.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    // `In`: a at 0, b at 8, c at 16 (a vec2 aligns to 16), s at 32, 48 bytes apart.
    const In = extern struct { a: u64, b: i64, c: [2]u64, s: u32, pad: [3]u32 = @splat(0) };
    const input = [2]In{
        .{ .a = 0x1234_5678_9abc_def0, .b = -1_000_000_000_000, .c = .{ 0xffff_ffff_0000_0001, 0x1_0000_0003 }, .s = 12 },
        .{ .a = std.math.maxInt(u64), .b = 5_000_000_000, .c = .{ 3, 7 }, .s = 63 },
    };
    const in_buf = try h.device.createBuffer(.{ .size = @sizeOf(@TypeOf(input)), .usage = .{ .storage = true, .copy_dst = true } });
    defer in_buf.deinit();
    h.queue.writeBuffer(in_buf, 0, std.mem.sliceAsBytes(&input));
    // `Out`: sum at 0 to halves at 56, cmp at 64, words at 72, back at 80 (16-aligned), f at 96, 112 bytes apart.
    const Out = extern struct { sum: u64, prod: u64, quo: u64, rem: u64, rot: u64, sar: i64, neg: i64, halves: u64, cmp: u32, pad0: u32, words: [2]u32, back: [2]i64, f: f32, pad1: [3]u32 };
    const out_buf = try h.device.createBuffer(.{ .size = 2 * @sizeOf(Out), .usage = .{ .storage = true, .copy_src = true } });
    defer out_buf.deinit();
    // `K`: m at 0, d at 8.
    const K = extern struct { m: u64, d: i64 };
    const k: K = .{ .m = 1 << 32, .d = -7 };
    const k_buf = try h.device.createBuffer(.{ .size = @sizeOf(K), .usage = .{ .uniform = true, .copy_dst = true } });
    defer k_buf.deinit();
    h.queue.writeBuffer(k_buf, 0, std.mem.asBytes(&k));
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    const group = try h.device.createBindGroup(.{ .layout = bgl, .entries = &.{ .bufferEntry(0, in_buf, 0, gpu.whole_size), .bufferEntry(1, out_buf, 0, gpu.whole_size), .bufferEntry(2, k_buf, 0, gpu.whole_size) } });
    defer group.deinit();
    const enc = try h.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, group);
    pass.dispatchWorkgroups(1, 1, 1);
    pass.end();
    pass.deinit();
    try h.submitAndWait(enc);
    const bytes = try h.readBuffer(alloc, out_buf, 2 * @sizeOf(Out));
    defer alloc.free(bytes);
    var got: [2]Out = undefined;
    @memcpy(std.mem.asBytes(&got), bytes);
    for (input, got) |x, o| {
        const d = x.c[0] | 1;
        const s: u6 = @intCast(x.s);
        try std.testing.expectEqual(x.a +% x.c[0], o.sum);
        try std.testing.expectEqual(x.a *% x.c[1] +% k.m, o.prod);
        try std.testing.expectEqual(x.a / d, o.quo);
        try std.testing.expectEqual(x.a % d, o.rem);
        try std.testing.expectEqual(std.math.rotl(u64, x.a, s), o.rot);
        try std.testing.expectEqual(x.b >> s, o.sar);
        try std.testing.expectEqual(-%x.b +% @as(i64, x.s) +% k.d, o.neg);
        try std.testing.expectEqual(@as(u64, @as(u32, @truncate(x.a))) *% (x.a >> 32), o.halves);
        const bits: u32 = @as(u32, @intFromBool(x.a < x.c[0])) | @as(u32, @intFromBool(x.b < 0)) << 1 | @as(u32, @intFromBool(@max(x.a, x.c[0]) == x.a)) << 2 | @as(u32, @intFromBool(@abs(x.b) > 5)) << 3 | @as(u32, @intFromBool(std.math.clamp(x.b, -3, 3) == 3)) << 4;
        try std.testing.expectEqual(bits, o.cmp);
        const words: [2]u32 = .{ @truncate(x.a), @truncate(x.a >> 32) };
        try std.testing.expectEqualSlices(u32, &words, &o.words);
        try std.testing.expectEqual(@as(i64, words[0]), o.back[0]);
        try std.testing.expectEqual(@as(i64, @as(i32, @bitCast(words[1]))), o.back[1]);
        const f: f32 = @as(f32, @floatFromInt(x.b)) + @as(f32, @floatFromInt(x.a));
        try std.testing.expectApproxEqRel(f, o.f, 1.0 / 1048576.0);
    }
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "shader-int64-atomics: every atomic function on 64-bit integers in storage memory, from 128 invocations of two workgroups" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{ .shader_int64, .shader_int64_atomics } });
    defer h.deinit();
    if (!h.has(.shader_int64_atomics)) return error.SkipZigTest;
    const R = extern struct { add: u64, sub: u64, umax: u64, umin: u64, or_: u64, xor: u64, and_: u64, smax: i64, smin: i64, xchg: u64, stored: u64, signed_add: i64 };
    const start = R{ .add = 0, .sub = 1 << 50, .umax = 0, .umin = std.math.maxInt(u64), .or_ = 0, .xor = 0, .and_ = std.math.maxInt(u64), .smax = std.math.minInt(i64), .smin = std.math.maxInt(i64), .xchg = std.math.maxInt(u64), .stored = 0, .signed_add = 0 };
    const got = try runAtomics(&h, R, wgz_shaders.int64_atomics_storage, start);
    const big: u64 = 1 << 40;
    try std.testing.expectEqual(128 * (big + 1), got.add);
    try std.testing.expectEqual((1 << 50) - 3 * 128, got.sub);
    try std.testing.expectEqual(big + 127, got.umax);
    try std.testing.expectEqual(big + 5, got.umin);
    // Every bit is set by some invocation (n mod 64 takes every value), and cleared by some.
    try std.testing.expectEqual(@as(u64, std.math.maxInt(u64)), got.or_);
    // 0 ^ 1 ^ ... ^ 127 is 0 in each half, and every bit of the mask is cleared by some invocation.
    try std.testing.expectEqual(@as(u64, 0), got.xor);
    try std.testing.expectEqual(@as(u64, 0), got.and_);
    try std.testing.expectEqual(@as(i64, 63), got.smax);
    try std.testing.expectEqual(-64 - @as(i64, 1 << 40), got.smin);
    try std.testing.expectEqual(@as(u64, 1), got.xchg >> 40);
    try std.testing.expect(got.xchg & (big - 1) < 128);
    try std.testing.expectEqual(big + 7, got.stored);
    try std.testing.expectEqual(@as(i64, -64), got.signed_add);
}

test "shader-int64-atomics: one of 128 invocations wins a 64-bit compare-exchange and leaves its number plus one, shifted" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{ .shader_int64, .shader_int64_atomics } });
    defer h.deinit();
    if (!h.has(.shader_int64_atomics)) return error.SkipZigTest;
    const R = extern struct { slot: u64, winners: u64 };
    const got = try runAtomics(&h, R, wgz_shaders.int64_atomics_compare_exchange, .{ .slot = 0, .winners = 0 });
    try std.testing.expectEqual(@as(u64, 1), got.winners);
    try std.testing.expect(got.slot & ((1 << 33) - 1) == 0 and got.slot >> 33 >= 1 and got.slot >> 33 <= 128);
}

test "shader-int64-atomics: a 64-bit workgroup atomic starts at zero, takes 64 adds beyond 32 bits and is read by atomicLoad after a barrier" {
    var h: Headless = undefined;
    try startHeadless(&h, .{ .optional_features = &.{ .shader_int64, .shader_int64_atomics } });
    defer h.deinit();
    if (!h.has(.shader_int64_atomics)) return error.SkipZigTest;
    // Each workgroup's first invocation adds its 64 times 2 to the power 33.
    try std.testing.expectEqual(@as(u64, 2 * 64) << 33, try runAtomics(&h, u64, wgz_shaders.int64_atomics_workgroup, 0));
}

/// The features the port must report on the devices wgz is tested on (`docs/design/native-features.md`, "Presence, measured"):
/// lavapipe on Linux, the Intel Arc 140T on Vulkan, and the Arc and WARP on D3D12. A slice that lands a feature adds it to the
/// rows of the devices that have it, so a test that skips itself for want of the feature fails there instead.
const presence = [_]struct {
    name: []const u8,
    backend: gpu.BackendType,
    /// The row is for an Android build, where the same adapter name is another device's (a gfxstream guest, not the driver).
    android: bool = false,
    features: []const gpu.Feature,
    /// Features the device must not report, where it lacks what they need: a row that lists none of them is not just stale.
    absent: []const gpu.Feature = &.{},
}{
    .{ .name = "llvmpipe", .backend = .vulkan, .features = &.{ .timestamp_query, .timestamp_query_inside_passes, .rg11b10_ufloat_renderable, .depth32_float_stencil8, .float32_filterable, .float32_blendable, .bgra8_unorm_storage, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .shader_int64, .shader_int64_atomics }, .absent = &.{ .subgroups, .texture_formats_tier1, .texture_formats_tier2 } },
    .{ .name = "Arc(TM) 140T", .backend = .vulkan, .features = &.{ .timestamp_query, .timestamp_query_inside_passes, .texture_formats_tier1, .texture_formats_tier2, .rg11b10_ufloat_renderable, .depth32_float_stencil8, .float32_filterable, .float32_blendable, .bgra8_unorm_storage, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64 }, .absent = &.{.shader_int64_atomics} },
    .{ .name = "Arc(TM) 140T", .backend = .vulkan, .android = true, .features = &.{ .timestamp_query, .texture_formats_tier1, .texture_formats_tier2, .rg11b10_ufloat_renderable, .depth32_float_stencil8, .float32_filterable, .float32_blendable, .bgra8_unorm_storage, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64 }, .absent = &.{ .timestamp_query_inside_passes, .binding_arrays, .shader_int64_atomics } },
    .{ .name = "Arc(TM) 140T", .backend = .d3d12, .features = &.{ .timestamp_query, .timestamp_query_inside_passes, .texture_formats_tier1, .texture_formats_tier2, .rg11b10_ufloat_renderable, .depth32_float_stencil8, .float32_filterable, .float32_blendable, .bgra8_unorm_storage, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64 }, .absent = &.{.shader_int64_atomics} },
    .{ .name = "Microsoft Basic Render Driver", .backend = .d3d12, .features = &.{ .timestamp_query, .timestamp_query_inside_passes, .texture_formats_tier1, .texture_formats_tier2, .rg11b10_ufloat_renderable, .depth32_float_stencil8, .float32_filterable, .float32_blendable, .bgra8_unorm_storage, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .shader_f16, .subgroups, .shader_int64, .shader_int64_atomics } },
};

test "pipeline cache: a device's cache seeds the next, whose pipelines work as before, and damaged bytes are ignored" {
    var first: Headless = undefined;
    try startHeadless(&first, .{ .pipeline_cache = &.{} });
    try computeRoundTripOn(&first);
    try drawTriangle(&first);
    const bytes = try first.device.pipelineCacheData(alloc);
    defer alloc.free(bytes);
    first.deinit();
    // Off the port there is no cache. On it the bytes hold the driver's data behind wgz's 32-byte header.
    if (gpu.impl != .port) return std.testing.expectEqual(@as(usize, 0), bytes.len);
    try std.testing.expect(bytes.len > 32);

    const damaged = try alloc.dupe(u8, bytes);
    defer alloc.free(damaged);
    damaged[damaged.len / 2] ^= 0x55;
    for ([_][]const u8{ bytes, damaged }) |seed| {
        var next: Headless = undefined;
        try startHeadless(&next, .{ .pipeline_cache = seed });
        defer next.deinit();
        try computeRoundTripOn(&next);
        try drawTriangle(&next);
        const again = try next.device.pipelineCacheData(alloc);
        defer alloc.free(again);
        try std.testing.expect(again.len > 32);
        try std.testing.expectEqual(@as(usize, 0), next.error_count);
    }
}

test "occlusion: a draw behind the depth buffer resolves to zero and one in front of it to nonzero" {
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    var run: occlusion_check.OcclusionCheck = undefined;
    try run.start(h.device, h.queue, null);
    defer run.deinit();
    var polls: u32 = 0;
    const v = while (polls < 100) : (polls += 1) {
        _ = h.device.poll(true);
        if (run.result()) |v| break v;
    } else return error.NoOcclusionResult;
    errdefer std.debug.print("occlusion check: covered {d}, visible {d}\n", .{ v.covered, v.visible });
    try std.testing.expect(v.ok());
    try std.testing.expectEqual(@as(usize, 0), h.error_count);
}

test "occlusion: nested queries, a query without a set and an end without a begin are validation errors" {
    if (!gpu.validates) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const tex = try h.device.createTexture(.{ .size = .{ .width = 4, .height = 4 }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true } });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    const set = try h.device.createQuerySet(.{ .type = .occlusion, .count = 2 });
    defer set.deinit();
    const Misuse = enum { nested, no_set, unmatched_end };
    for (std.enums.values(Misuse), 1..) |misuse, errors| {
        const enc = try h.device.createCommandEncoder(null);
        defer enc.deinit();
        const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
        const pass = try enc.beginRenderPass(.{ .color_attachments = &attachments, .occlusion_query_set = if (misuse == .no_set) null else set });
        switch (misuse) {
            .nested => {
                pass.beginOcclusionQuery(0);
                pass.beginOcclusionQuery(1);
                pass.endOcclusionQuery();
            },
            .no_set => {
                pass.beginOcclusionQuery(0);
                pass.endOcclusionQuery();
            },
            .unmatched_end => pass.endOcclusionQuery(),
        }
        pass.end();
        pass.deinit();
        const cb = enc.finish() catch null;
        if (cb) |b| b.deinit();
        _ = h.device.poll(true);
        h.instance.processEvents();
        try std.testing.expectEqual(errors, h.error_count);
    }
}

test "the port reports the presence table's features on lavapipe, the Arc and WARP" {
    if (gpu.impl != .port) return error.SkipZigTest;
    var h: Headless = undefined;
    try startHeadless(&h, .{});
    defer h.deinit();
    const android = @import("builtin").target.abi.isAndroid();
    const row = for (presence) |r| {
        if (r.backend == h.info.backend and r.android == android and std.mem.indexOf(u8, h.info.name(), r.name) != null) break r;
    } else return error.SkipZigTest;
    const have = h.adapter.features();
    for (row.absent) |f| if (have.contains(f)) {
        std.debug.print("{s} reports {t}\n", .{ h.info.name(), f });
        return error.TestExpectedEqual;
    };
    // A run forced onto the Vulkan 1.1 path (`WGZ_VK_FORCE_1_1=1`, the port's own tests) has no Vulkan 1.2 feature, so no
    // `multi_draw_indirect_count` and no `binding_arrays`.
    const on_1_1 = h.info.backend == .vulkan and if (std.c.getenv("WGZ_VK_FORCE_1_1")) |v| std.mem.eql(u8, std.mem.span(v), "1") else false;
    const vulkan_1_2 = gpu.FeatureSet.initMany(&.{ .multi_draw_indirect_count, .binding_arrays });
    if (on_1_1) try std.testing.expect(!have.contains(.multi_draw_indirect_count) and !have.contains(.binding_arrays));
    for (row.features) |f| if (!(on_1_1 and vulkan_1_2.contains(f)) and !have.contains(f)) {
        std.debug.print("{s} does not report {t}\n", .{ h.info.name(), f });
        return error.TestExpectedEqual;
    };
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

    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.msaa });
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
    try std.testing.expectEqual(gpu.ErrorType.validation, h.last_error_type);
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
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.reversed_z });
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
    const module = try h.device.createShaderModule(.{ .code = wgz_shaders.stencil });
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
        const module = try h.device.createShaderModule(.{ .code = wgz_shaders.stencil });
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

test "the default error callback writes the kind and the message through its log function" {
    const Sink = struct {
        var line: [64]u8 = undefined;
        var len: usize = 0;
        fn write(comptime fmt: []const u8, args: anytype) void {
            len = (std.fmt.bufPrint(&line, fmt, args) catch unreachable).len;
        }
    };
    const callback = gpu.loggingOnError(Sink.write);
    callback(.validation, "bad bind group", null);
    try std.testing.expectEqualStrings("wgpu validation: bad bind group", Sink.line[0..Sink.len]);
}
