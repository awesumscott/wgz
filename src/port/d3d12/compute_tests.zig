//! Compute on the D3D12 backend, through the exported `wgpu*` functions: shader modules of DXIL containers the build compiled from
//! WGSL (`fixtures/shaders.zig`, as a consumer's set), compute pipelines over root signatures, and dispatches with their barriers,
//! their groups' tables and `num_workgroups` in the system constants. The scenarios run on `fake_d3d12.zig`, which checks every
//! call and the state each descriptor's resource is in but runs no shader, and, on Windows, on the system's D3D12 on the GPU and on
//! WARP with the debug layer on, where each one checks what its shader computed. On Windows what the runtime and the debug layer
//! check of a container's digest is measured too. The core's pipeline and pass rules are the core's, tested once
//! (`compute_tests.zig`).
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const fault = @import("fault");
const shaders = @import("d3d12_test_shaders");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const pipeline_mod = @import("../pipeline.zig");
const bind_group_mod = @import("../bind_group.zig");
const buffer_mod = @import("../buffer.zig");
const dxil_container = @import("wgsl").dxil.container;
const fake = @import("fake_d3d12.zig");
const gpu = @import("../fake/gpu.zig");
const d3d_device = @import("device.zig");
const bt = @import("buffer_tests.zig");

const t = std.testing;
const dc = d3d.c;
const Rig = bt.Rig;

const storage = c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_CopySrc | c.WGPUBufferUsage_CopyDst;
const map_read = c.WGPUBufferUsage_MapRead | c.WGPUBufferUsage_CopyDst;

// ---------------------------------------------------------------- helpers

/// The shader module of `code`: its DXIL and reflection chained, as the wgz module chains a `ShaderCode` for a D3D12 device.
fn module(rig: *Rig, code: abi.ShaderCode) c.WGPUShaderModule {
    var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = @constCast(&code.reflection.chain), .sType = abi.s_type_dxil }, .entry_count = code.dxil.len, .entries = code.dxil.ptr };
    const desc: c.WGPUShaderModuleDescriptor = .{ .nextInChain = &dxil.chain };
    return port.wgpuDeviceCreateShaderModule(rig.dev, &desc);
}

/// The compute pipeline of `code`'s entry point `main` over `layout` (null: derived from the shader).
fn pipeline(rig: *Rig, code: abi.ShaderCode, layout: c.WGPUPipelineLayout) c.WGPUComputePipeline {
    const m = module(rig, code);
    defer port.wgpuShaderModuleRelease(m);
    return port.wgpuDeviceCreateComputePipeline(rig.dev, &.{ .layout = layout, .compute = .{ .module = m, .entryPoint = .{ .data = "main", .length = 4 } } });
}

/// A group of `entries` for group `index` of `p`'s layout.
fn group(rig: *Rig, p: c.WGPUComputePipeline, index: u32, entries: []const c.WGPUBindGroupEntry) c.WGPUBindGroup {
    const l = port.wgpuComputePipelineGetBindGroupLayout(p, index);
    defer port.wgpuBindGroupLayoutRelease(l);
    return port.wgpuDeviceCreateBindGroup(rig.dev, &.{ .layout = l, .entryCount = entries.len, .entries = entries.ptr });
}

fn whole(binding: u32, b: c.WGPUBuffer, size: u64) c.WGPUBindGroupEntry {
    return .{ .binding = binding, .buffer = b, .size = size };
}

/// A dispatch: its pipeline, its groups from group 0, its size.
const Dispatch = struct { pipeline: c.WGPUComputePipeline, groups: []const c.WGPUBindGroup, count: [3]u32 };

/// Records `list` in one compute pass of `enc`.
fn pass(enc: c.WGPUCommandEncoder, list: []const Dispatch) void {
    const p = port.wgpuCommandEncoderBeginComputePass(enc, null);
    for (list) |d| {
        port.wgpuComputePassEncoderSetPipeline(p, d.pipeline);
        for (d.groups, 0..) |g, i| port.wgpuComputePassEncoderSetBindGroup(p, @intCast(i), g, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(p, d.count[0], d.count[1], d.count[2]);
    }
    port.wgpuComputePassEncoderEnd(p);
    port.wgpuComputePassEncoderRelease(p);
}

/// Ends `enc` and submits it.
fn submit(rig: *Rig, enc: c.WGPUCommandEncoder) void {
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
}

/// The words of `b` from the start, read back through a copy; null on the fake, which runs no shader.
fn words(rig: *Rig, b: c.WGPUBuffer, comptime n: usize, out: *[n]u32) !?*[n]u32 {
    const rb = rig.buffer(map_read, n * 4);
    defer port.wgpuBufferRelease(rb);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, b, 0, rb, 0, n * 4);
    submit(rig, enc);
    const bytes = try rig.read(rb, 0, n * 4);
    for (out, 0..) |*w, i| w.* = std.mem.readInt(u32, bytes[i * 4 ..][0..4], .little);
    port.wgpuBufferUnmap(rb);
    return if (onFake(rig)) null else out;
}

/// Whether `rig` runs on the fake.
fn onFake(rig: *Rig) bool {
    return rig.result.devicePtr().hal.d3d12.entry == fake.entryPoints();
}

/// A buffer of `usage` holding `data`.
fn wordsBuffer(rig: *Rig, usage: u64, data: []const u32) c.WGPUBuffer {
    return rig.filled(usage, std.mem.sliceAsBytes(data));
}

/// Fails, saying why, if the device reported an error.
fn noErrors(rig: *Rig) !void {
    if (rig.result.errors != 0) std.debug.print("device error: {s}\n", .{rig.result.error_text[0..rig.result.error_len]});
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

// ---------------------------------------------------------------- scenarios on every device

/// `num_workgroups` reaches the shader through the system constants, per dispatch: two passes of other sizes, each copied out
/// before the next.
fn dispatchSize(rig: *Rig) !void {
    const p = pipeline(rig, shaders.dispatch_info, null);
    defer port.wgpuComputePipelineRelease(p);
    const out = rig.buffer(storage, 64 * 4);
    defer port.wgpuBufferRelease(out);
    const g = group(rig, p, 0, &.{whole(0, out, 64 * 4)});
    defer port.wgpuBindGroupRelease(g);
    const first = rig.buffer(storage, 64 * 4);
    defer port.wgpuBufferRelease(first);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 3, 2, 1 } }});
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, out, 0, first, 0, 64 * 4);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 1, 2, 3 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [16]u32 = undefined;
    if (try words(rig, first, 16, &buf)) |w| {
        try t.expectEqualSlices(u32, &.{ 3, 2, 1 }, w[0..3]);
        // 6 workgroups of 2: every invocation wrote its index plus one.
        for (w[4..16], 1..) |v, k| try t.expectEqual(@as(u32, @intCast(k)), v);
    }
    if (try words(rig, out, 16, &buf)) |w| try t.expectEqualSlices(u32, &.{ 1, 2, 3 }, w[0..3]);
}

/// Immediates reach the shader as root constants at `b1, space8`: set before the pipeline, partly changed between two dispatches,
/// each seeing its own.
fn immediateConstants(rig: *Rig) !void {
    const p = pipeline(rig, shaders.immediates, null);
    defer port.wgpuComputePipelineRelease(p);
    const first = rig.buffer(storage, 16);
    defer port.wgpuBufferRelease(first);
    const second = rig.buffer(storage, 16);
    defer port.wgpuBufferRelease(second);
    const g1 = group(rig, p, 0, &.{whole(0, first, 16)});
    defer port.wgpuBindGroupRelease(g1);
    const g2 = group(rig, p, 0, &.{whole(0, second, 16)});
    defer port.wgpuBindGroupRelease(g2);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const cp = port.wgpuCommandEncoderBeginComputePass(enc, null);
    const a = [_]u32{10};
    const rest = [_]u32{ 20, 30, 40 };
    port.wgpuComputePassEncoderSetImmediates(cp, 0, &a, 4);
    port.wgpuComputePassEncoderSetImmediates(cp, 8, &rest, 12);
    port.wgpuComputePassEncoderSetPipeline(cp, p);
    port.wgpuComputePassEncoderSetBindGroup(cp, 0, g1, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(cp, 1, 1, 1);
    const changed = [_]u32{11};
    port.wgpuComputePassEncoderSetImmediates(cp, 0, &changed, 4);
    port.wgpuComputePassEncoderSetBindGroup(cp, 0, g2, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(cp, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(cp);
    port.wgpuComputePassEncoderRelease(cp);
    submit(rig, enc);
    try noErrors(rig);
    var buf: [4]u32 = undefined;
    if (try words(rig, first, 4, &buf)) |w| try t.expectEqualSlices(u32, &.{ 10, 20, 30, 40 }, w);
    if (try words(rig, second, 4, &buf)) |w| try t.expectEqualSlices(u32, &.{ 11, 20, 30, 40 }, w);
    if (onFake(rig)) {
        // Both dispatches set the layout's 24 bytes (six words) of root constants.
        try t.expectEqual(@as(u32, 2), fake.seen.immediate_sets);
        const last = fake.seen.last_immediates;
        try t.expect(last.compute and last.offset == 0);
        try t.expectEqualSlices(u32, &.{ 11, 0, 20, 30, 40, 0 }, last.words[0..last.count]);
    }
}

/// A uniform and a read-only storage buffer in group 0 and a storage buffer in group 1, over an explicit layout: two view tables.
fn twoGroups(rig: *Rig) !void {
    var src_words: [100]u32 = undefined;
    for (&src_words, 0..) |*w, i| w.* = @intCast(i);
    const params = wordsBuffer(rig, c.WGPUBufferUsage_Uniform, &.{ 3, 7, 0, 0 });
    defer port.wgpuBufferRelease(params);
    const src = wordsBuffer(rig, c.WGPUBufferUsage_Storage, &src_words);
    defer port.wgpuBufferRelease(src);
    const dst = rig.buffer(storage, 100 * 4);
    defer port.wgpuBufferRelease(dst);
    const e0 = [_]c.WGPUBindGroupLayoutEntry{
        .{ .binding = 0, .visibility = c.WGPUShaderStage_Compute, .buffer = .{ .type = c.WGPUBufferBindingType_Uniform } },
        .{ .binding = 1, .visibility = c.WGPUShaderStage_Compute, .buffer = .{ .type = c.WGPUBufferBindingType_ReadOnlyStorage } },
    };
    const e1 = [_]c.WGPUBindGroupLayoutEntry{.{ .binding = 0, .visibility = c.WGPUShaderStage_Compute, .buffer = .{ .type = c.WGPUBufferBindingType_Storage } }};
    const l0 = port.wgpuDeviceCreateBindGroupLayout(rig.dev, &.{ .entryCount = e0.len, .entries = &e0 });
    defer port.wgpuBindGroupLayoutRelease(l0);
    const l1 = port.wgpuDeviceCreateBindGroupLayout(rig.dev, &.{ .entryCount = e1.len, .entries = &e1 });
    defer port.wgpuBindGroupLayoutRelease(l1);
    const pl = port.wgpuDeviceCreatePipelineLayout(rig.dev, &.{ .bindGroupLayoutCount = 2, .bindGroupLayouts = &[_]c.WGPUBindGroupLayout{ l0, l1 } });
    defer port.wgpuPipelineLayoutRelease(pl);
    const p = pipeline(rig, shaders.scale, pl);
    defer port.wgpuComputePipelineRelease(p);
    const g0 = group(rig, p, 0, &.{ whole(0, params, 16), whole(1, src, 400) });
    defer port.wgpuBindGroupRelease(g0);
    const g1 = group(rig, p, 1, &.{whole(0, dst, 400)});
    defer port.wgpuBindGroupRelease(g1);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{ g0, g1 }, .count = .{ 2, 1, 1 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [100]u32 = undefined;
    if (try words(rig, dst, 100, &buf)) |w| for (w, 0..) |v, i| try t.expectEqual(@as(u32, @intCast(i * 3 + 7)), v);
}

/// Two dispatches in one pass write the same buffer (a UAV barrier between), and the next pass reads it as a read-only storage
/// buffer (a transition), with two pipelines whose layouts differ.
fn chained(rig: *Rig) !void {
    var start: [128]u32 = undefined;
    for (&start, 0..) |*w, i| w.* = @intCast(i * 10);
    const data = wordsBuffer(rig, storage, &start);
    defer port.wgpuBufferRelease(data);
    const params = wordsBuffer(rig, c.WGPUBufferUsage_Uniform, &.{ 2, 1, 0, 0 });
    defer port.wgpuBufferRelease(params);
    const dst = rig.buffer(storage, 128 * 4);
    defer port.wgpuBufferRelease(dst);
    const inc = pipeline(rig, shaders.increment, null);
    defer port.wgpuComputePipelineRelease(inc);
    const scale = pipeline(rig, shaders.scale, null);
    defer port.wgpuComputePipelineRelease(scale);
    const gi = group(rig, inc, 0, &.{whole(0, data, 512)});
    defer port.wgpuBindGroupRelease(gi);
    const g0 = group(rig, scale, 0, &.{ whole(0, params, 16), whole(1, data, 512) });
    defer port.wgpuBindGroupRelease(g0);
    const g1 = group(rig, scale, 1, &.{whole(0, dst, 512)});
    defer port.wgpuBindGroupRelease(g1);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const twice: Dispatch = .{ .pipeline = inc, .groups = &.{gi}, .count = .{ 2, 1, 1 } };
    pass(enc, &.{ twice, twice });
    pass(enc, &.{.{ .pipeline = scale, .groups = &.{ g0, g1 }, .count = .{ 2, 1, 1 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [128]u32 = undefined;
    if (try words(rig, dst, 128, &buf)) |w| for (w, 0..) |v, i| try t.expectEqual(@as(u32, @intCast((i * 10 + 2) * 2 + 1)), v);
}

/// A sampled texture read through a sampler and a storage texture written by one dispatch: a view table and a sampler table.
fn textures(rig: *Rig) !void {
    const size: c.WGPUExtent3D = .{ .width = 8, .height = 8, .depthOrArrayLayers = 1 };
    const src = port.wgpuDeviceCreateTexture(rig.dev, &.{ .usage = c.WGPUTextureUsage_TextureBinding | c.WGPUTextureUsage_CopyDst, .dimension = c.WGPUTextureDimension_2D, .size = size, .format = c.WGPUTextureFormat_RGBA8Unorm, .mipLevelCount = 1, .sampleCount = 1 });
    defer port.wgpuTextureRelease(src);
    const dst = port.wgpuDeviceCreateTexture(rig.dev, &.{ .usage = c.WGPUTextureUsage_StorageBinding | c.WGPUTextureUsage_CopySrc, .dimension = c.WGPUTextureDimension_2D, .size = size, .format = c.WGPUTextureFormat_RGBA8Unorm, .mipLevelCount = 1, .sampleCount = 1 });
    defer port.wgpuTextureRelease(dst);
    const texels = bt.pattern(8 * 8 * 4, 11);
    port.wgpuQueueWriteTexture(rig.queue, &.{ .texture = src, .aspect = c.WGPUTextureAspect_All }, &texels, texels.len, &.{ .bytesPerRow = 32, .rowsPerImage = 8 }, &size);
    const sv = port.wgpuTextureCreateView(src, null);
    defer port.wgpuTextureViewRelease(sv);
    const dv = port.wgpuTextureCreateView(dst, null);
    defer port.wgpuTextureViewRelease(dv);
    const p = pipeline(rig, shaders.swizzle, null);
    defer port.wgpuComputePipelineRelease(p);
    const smp = port.wgpuDeviceCreateSampler(rig.dev, &.{ .lodMaxClamp = 32, .maxAnisotropy = 1 });
    defer port.wgpuSamplerRelease(smp);
    const g = group(rig, p, 0, &.{ .{ .binding = 0, .textureView = sv }, .{ .binding = 1, .textureView = dv }, .{ .binding = 2, .sampler = smp } });
    defer port.wgpuBindGroupRelease(g);
    const out = rig.buffer(storage, 256 * 8);
    defer port.wgpuBufferRelease(out);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 2, 2, 1 } }});
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &.{ .texture = dst, .aspect = c.WGPUTextureAspect_All }, &.{ .buffer = out, .layout = .{ .bytesPerRow = 256, .rowsPerImage = 8 } }, &size);
    submit(rig, enc);
    try noErrors(rig);
    var buf: [64 * 8]u32 = undefined;
    if (try words(rig, out, 64 * 8, &buf)) |w| for (0..8) |y| for (0..8) |x| {
        const at = (y * 8 + x) * 4;
        const want = [4]u8{ texels[at + 2], texels[at + 1], texels[at], texels[at + 3] };
        try t.expectEqual(std.mem.readInt(u32, &want, .little), w[y * 64 + x]);
    };
}

/// Workgroup memory starts zeroed: the emitter has a workgroup's invocations share the zeroing and wait at a barrier.
fn workgroupMemory(rig: *Rig) !void {
    const n = 256;
    const out = rig.buffer(storage, n * 4);
    defer port.wgpuBufferRelease(out);
    const p = pipeline(rig, shaders.workgroup, null);
    defer port.wgpuComputePipelineRelease(p);
    const g = group(rig, p, 0, &.{whole(0, out, n * 4)});
    defer port.wgpuBindGroupRelease(g);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 4, 1, 1 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [n]u32 = undefined;
    if (try words(rig, out, n, &buf)) |w| for (0..4) |wg| for (0..64) |i| try t.expectEqual(@as(u32, @intCast(i + wg)), w[wg * 64 + i]);
}

/// The synchronization built-ins: a workgroup sums its words in group-shared memory behind group barriers, hands the sum to
/// every invocation with `workgroupUniformLoad`, and reads a neighbour's storage write after `storageBarrier` (a global UAV fence).
fn reduction(rig: *Rig) !void {
    const groups = 4;
    var input: [groups * 64]u32 = undefined;
    for (&input, 0..) |*w, k| w.* = @intCast(k);
    const src = wordsBuffer(rig, storage, &input);
    defer port.wgpuBufferRelease(src);
    const n = groups * 128;
    const out = rig.buffer(storage, n * 4);
    defer port.wgpuBufferRelease(out);
    const p = pipeline(rig, shaders.reduce, null);
    defer port.wgpuComputePipelineRelease(p);
    const g = group(rig, p, 0, &.{ whole(0, src, input.len * 4), whole(1, out, n * 4) });
    defer port.wgpuBindGroupRelease(g);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ groups, 1, 1 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [n]u32 = undefined;
    if (try words(rig, out, n, &buf)) |w| for (0..groups) |wg| {
        // The sum of 64 wg + i over the workgroup's 64 invocations.
        const sum: u32 = @intCast(4096 * wg + 2016);
        for (0..64) |i| {
            try t.expectEqual(sum + @as(u32, @intCast(i)), w[wg * 128 + i]);
            try t.expectEqual(sum + 64 - @as(u32, @intCast(i)), w[wg * 128 + 64 + i]);
        }
    };
}

/// Indirect dispatches of a shader that reads `num_workgroups`: the pre-pass copies each record's counts, writes them led by the
/// system constants, and `ExecuteIndirect` with the pipeline's signature sets both, so the shader reads the size the GPU read. A
/// record with a count above the limit dispatches nothing. On the fake, which runs no shader, the pre-pass's output is not known
/// and runs nothing; the calls and their states are checked.
fn indirectDispatch(rig: *Rig) !void {
    const p = pipeline(rig, shaders.dispatch_info, null);
    defer port.wgpuComputePipelineRelease(p);
    const args = wordsBuffer(rig, c.WGPUBufferUsage_Indirect, &.{ 0, 3, 2, 1, 1, 70000, 1 });
    defer port.wgpuBufferRelease(args);
    var outs: [2]c.WGPUBuffer = undefined;
    var groups: [2]c.WGPUBindGroup = undefined;
    for (&outs, &groups) |*o, *g| {
        o.* = rig.buffer(storage, 64 * 4);
        g.* = group(rig, p, 0, &.{whole(0, o.*, 64 * 4)});
    }
    defer for (outs, groups) |o, g| {
        port.wgpuBindGroupRelease(g);
        port.wgpuBufferRelease(o);
    };
    const before = fake.seen.indirect_executes;
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const cp = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(cp, p);
    for (groups, [_]u64{ 4, 16 }) |g, offset| {
        port.wgpuComputePassEncoderSetBindGroup(cp, 0, g, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroupsIndirect(cp, args, offset);
    }
    port.wgpuComputePassEncoderEnd(cp);
    port.wgpuComputePassEncoderRelease(cp);
    submit(rig, enc);
    try noErrors(rig);
    var buf: [16]u32 = undefined;
    if (try words(rig, outs[0], 16, &buf)) |w| {
        try t.expectEqualSlices(u32, &.{ 3, 2, 1 }, w[0..3]);
        for (w[4..16], 1..) |v, k| try t.expectEqual(@as(u32, @intCast(k)), v);
    } else try t.expectEqual(before + 2, fake.seen.indirect_executes);
    if (try words(rig, outs[1], 16, &buf)) |w| try t.expectEqualSlices(u32, &@as([16]u32, @splat(0)), w);
}

/// One texture bound through a read-only storage binding and a sampled one in the same dispatch (`read_both`): both are reads,
/// which WebGPU allows together, so the texture is in one shader-resource state that serves both (a read-only storage texture is
/// an SRV).
fn readOnlyAndSampled(rig: *Rig) !void {
    const size: c.WGPUExtent3D = .{ .width = 4, .height = 4, .depthOrArrayLayers = 1 };
    const tex = port.wgpuDeviceCreateTexture(rig.dev, &.{ .usage = c.WGPUTextureUsage_StorageBinding | c.WGPUTextureUsage_TextureBinding | c.WGPUTextureUsage_CopyDst, .dimension = c.WGPUTextureDimension_2D, .size = size, .format = c.WGPUTextureFormat_R32Uint, .mipLevelCount = 1, .sampleCount = 1 });
    defer port.wgpuTextureRelease(tex);
    var texels: [16]u32 = undefined;
    for (&texels, 0..) |*v, i| v.* = @intCast(i * 3 + 1);
    port.wgpuQueueWriteTexture(rig.queue, &.{ .texture = tex, .aspect = c.WGPUTextureAspect_All }, &texels, 64, &.{ .bytesPerRow = 16, .rowsPerImage = 4 }, &size);
    const view = port.wgpuTextureCreateView(tex, null);
    defer port.wgpuTextureViewRelease(view);
    const p = pipeline(rig, shaders.read_both, null);
    defer port.wgpuComputePipelineRelease(p);
    const out = rig.buffer(storage, 64);
    defer port.wgpuBufferRelease(out);
    const g = group(rig, p, 0, &.{ .{ .binding = 0, .textureView = view }, .{ .binding = 1, .textureView = view }, whole(2, out, 64) });
    defer port.wgpuBindGroupRelease(g);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 1, 1, 1 } }});
    submit(rig, enc);
    try noErrors(rig);
    var buf: [16]u32 = undefined;
    if (try words(rig, out, 16, &buf)) |w| for (w, texels) |got, texel| try t.expectEqual(texel * 3, got);
}

const scenarios = .{ dispatchSize, twoGroups, chained, textures, workgroupMemory, reduction, immediateConstants, indirectDispatch, readOnlyAndSampled };

test "compute on the fake: pipelines over root signatures, dispatches with their tables, constants and barriers" {
    inline for (scenarios) |s| {
        var rig: Rig = undefined;
        try rig.init(.{});
        try s(&rig);
        try t.expectEqual(@as(u32, 0), fake.seen.bad_shaders);
        try t.expectEqual(@as(u32, 0), fake.seen.uav_hazards);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "compute on the system's D3D12, on the GPU and on WARP: what each shader computed (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        inline for (scenarios) |s| {
            var rig: Rig = undefined;
            try rig.initOn(try instance_mod.createSystem(), options);
            defer rig.deinit();
            try s(&rig);
        }
    }
}

// ---------------------------------------------------------------- what the fake sees

test "a dispatch sets num_workgroups only for a shader that reads it, and one root signature serves pipelines of one layout" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const out = rig.buffer(storage, 64 * 4);
    const info = pipeline(&rig, shaders.dispatch_info, null);
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(info, 0);
    const pl = port.wgpuDeviceCreatePipelineLayout(rig.dev, &.{ .bindGroupLayoutCount = 1, .bindGroupLayouts = &[_]c.WGPUBindGroupLayout{bgl} });
    port.wgpuBindGroupLayoutRelease(bgl);
    const inc = pipeline(&rig, shaders.increment, pl);
    const info_same = pipeline(&rig, shaders.dispatch_info, pl);
    const g = group(&rig, info_same, 0, &.{whole(0, out, 64 * 4)});
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{
        .{ .pipeline = info_same, .groups = &.{g}, .count = .{ 4, 5, 6 } },
        .{ .pipeline = inc, .groups = &.{g}, .count = .{ 1, 1, 1 } },
    });
    const roots_before = fake.seen.compute_roots_set;
    const tables_before = fake.seen.tables_set;
    submit(&rig, enc);
    try noErrors(&rig);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqual(@as(u32, 2), fake.seen.dispatches);
    // `increment` does not read num_workgroups, so the constants set for the first dispatch are what the second runs with.
    try t.expectEqual(@as(?[3]u32, .{ 4, 5, 6 }), fake.seen.last_dispatch.constants);
    try t.expectEqual(@as(u32, 1), fake.seen.last_dispatch.descriptors);
    // Both pipelines are over `pl`: its root signature is set once, and the group's table once.
    try t.expectEqual(roots_before + 1, fake.seen.compute_roots_set);
    try t.expectEqual(tables_before + 1, fake.seen.tables_set);
    try t.expectEqual(@as(u32, 0), fake.seen.uav_hazards);
    for ([_]c.WGPUComputePipeline{ info, inc, info_same }) |p| port.wgpuComputePipelineRelease(p);
    port.wgpuBindGroupRelease(g);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBufferRelease(out);
    rig.deinit();
    try fake.expectNothingLive();
}

fn halPipeline(p: c.WGPUComputePipeline) *const hal.ComputePipeline {
    return &object.cast(pipeline_mod.ComputePipeline, p, "test").hal.?;
}

fn halLayoutOf(p: c.WGPUComputePipeline) *const hal.PipelineLayout {
    return &object.cast(pipeline_mod.ComputePipeline, p, "test").layout.?.hal.?;
}

fn halGroup(g: c.WGPUBindGroup) *const hal.BindGroup {
    return &object.cast(bind_group_mod.BindGroup, g, "test").hal.?;
}

/// Closes and executes `cmd` on its own, then waits for the queue.
fn execute(rig: *Rig, cmd: d3d_device.Commands) !void {
    const dev = &rig.result.devicePtr().hal.d3d12;
    try d3d.call(cmd.list, "Close", .{});
    cmd.open = false;
    const one = [1][*c]dc.ID3D12CommandList{@ptrCast(cmd.list)};
    try d3d.call(dev.queue, "ExecuteCommandLists", .{ @as(dc.UINT, 1), &one });
    try dev.waitQueue();
    dev.recycleCommands(cmd);
}

/// Expects `n` more violations than `before`, and forgets them.
fn expectViolations(before: u32, n: u32) !void {
    try t.expectEqual(before + n, gpu.log.violations);
    gpu.log.violations = before;
}

test "the fake catches a dispatch with no pipeline, no root signature, another's pipeline, a table not set, a UAV write not waited for, and dispatch records the CPU wrote" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const out = rig.buffer(storage, 256);
    const info = pipeline(&rig, shaders.dispatch_info, null);
    const inc = pipeline(&rig, shaders.increment, null);
    const g = group(&rig, inc, 0, &.{whole(0, out, 256)});
    try noErrors(&rig);
    const dev = &rig.result.devicePtr().hal.d3d12;
    const v = gpu.log.violations;

    // As the backend records it: the pipeline, its table, two dispatches with a UAV barrier between.
    var cmd = try dev.beginCommands();
    dev.bindComputePipeline(cmd, halPipeline(inc));
    dev.bindGroup(cmd, true, halLayoutOf(inc), 0, halGroup(g));
    dev.dispatch(cmd, 1, 1, 1);
    const barrier = @import("commands.zig").resourceBarrier(.uav, object.cast(buffer_mod.Buffer, out, "test").hal.?.d3d12.resource, @import("sync.zig").all_subresources);
    d3d.invoke(cmd.list, "ResourceBarrier", .{ @as(dc.UINT, 1), &barrier });
    dev.dispatch(cmd, 1, 1, 1);
    try execute(&rig, cmd);
    try t.expectEqual(@as(u32, 2), fake.seen.dispatches);
    try t.expectEqual(@as(?[3]u32, null), fake.seen.last_dispatch.constants);
    try t.expectEqual(v, gpu.log.violations);

    // No barrier between the two writes.
    cmd = try dev.beginCommands();
    dev.bindComputePipeline(cmd, halPipeline(inc));
    dev.bindGroup(cmd, true, halLayoutOf(inc), 0, halGroup(g));
    dev.dispatch(cmd, 1, 1, 1);
    dev.dispatch(cmd, 1, 1, 1);
    try execute(&rig, cmd);
    try t.expectEqual(@as(u32, 1), fake.seen.uav_hazards);
    try expectViolations(v, 1);

    // No pipeline; then no root signature (a pipeline state set directly); then a pipeline over another root signature; then a
    // table the root signature has not set.
    cmd = try dev.beginCommands();
    d3d.invoke(cmd.list, "Dispatch", .{ @as(dc.UINT, 1), @as(dc.UINT, 1), @as(dc.UINT, 1) });
    try expectViolations(v, 1);
    d3d.invoke(cmd.list, "SetPipelineState", .{halPipeline(inc).d3d12.state});
    d3d.invoke(cmd.list, "Dispatch", .{ @as(dc.UINT, 1), @as(dc.UINT, 1), @as(dc.UINT, 1) });
    try expectViolations(v, 1);
    dev.bindComputePipeline(cmd, halPipeline(info));
    d3d.invoke(cmd.list, "SetPipelineState", .{halPipeline(inc).d3d12.state});
    d3d.invoke(cmd.list, "Dispatch", .{ @as(dc.UINT, 1), @as(dc.UINT, 1), @as(dc.UINT, 1) });
    try expectViolations(v, 1);
    // The list's pipeline state is `inc`'s, set behind the backend's back, so `info`'s is set directly too.
    d3d.invoke(cmd.list, "SetPipelineState", .{halPipeline(info).d3d12.state});
    const wrong_pipeline = gpu.log.last_violation_line;
    dev.dispatch(cmd, 1, 1, 1);
    try expectViolations(v, 1);
    try t.expect(gpu.log.last_violation_line != wrong_pipeline);
    // Constants of a parameter that holds none, or not all three words of the system constants.
    const words3 = [3]u32{ 1, 2, 3 };
    d3d.invoke(cmd.list, "SetComputeRoot32BitConstants", .{ @as(dc.UINT, 0), @as(dc.UINT, 3), @as(?*const anyopaque, &words3), @as(dc.UINT, 0) });
    d3d.invoke(cmd.list, "SetComputeRoot32BitConstants", .{ @as(dc.UINT, halLayoutOf(info).d3d12.system), @as(dc.UINT, 2), @as(?*const anyopaque, &words3), @as(dc.UINT, 1) });
    try expectViolations(v, 2);
    try execute(&rig, cmd);

    // Dispatch records the CPU wrote, which the port never gives (it rewrites every indirect dispatch): their buffer, in COMMON at
    // the list's start, is promoted to COPY_SOURCE by a copy and then to INDIRECT_ARGUMENT as well, which the fake allows, and
    // the records are refused.
    const records = rig.filled(c.WGPUBufferUsage_Indirect | c.WGPUBufferUsage_CopySrc, std.mem.sliceAsBytes(&[_]u32{ 1, 1, 1 }));
    const copy = rig.buffer(c.WGPUBufferUsage_CopyDst, 16);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    const records_hal = &object.cast(buffer_mod.Buffer, records, "test").hal.?.d3d12;
    const executes = fake.seen.indirect_executes;
    cmd = try dev.beginCommands();
    dev.bindComputePipeline(cmd, halPipeline(inc));
    dev.bindGroup(cmd, true, halLayoutOf(inc), 0, halGroup(g));
    d3d.invoke(cmd.list, "CopyBufferRegion", .{ object.cast(buffer_mod.Buffer, copy, "test").hal.?.d3d12.resource, @as(u64, 0), records_hal.resource, @as(u64, 0), @as(u64, 12) });
    dev.dispatchIndirect(cmd, records_hal, 0, false);
    try execute(&rig, cmd);
    try t.expectEqual(executes + 1, fake.seen.indirect_executes);
    try t.expectEqual(@as(u32, 0), fake.seen.indirect_records);
    try expectViolations(v, 1);
    port.wgpuBufferRelease(copy);
    port.wgpuBufferRelease(records);

    port.wgpuBindGroupRelease(g);
    port.wgpuComputePipelineRelease(inc);
    port.wgpuComputePipelineRelease(info);
    port.wgpuBufferRelease(out);
    rig.deinit();
    try fake.expectNothingLive();
}

test "the fake refuses a shader that is not a container, has a digest that is not its hash, is of another stage, lacks a part, or binds what the root signature lacks" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const info = pipeline(&rig, shaders.dispatch_info, null);
    try noErrors(&rig);
    const dev = &rig.result.devicePtr().hal.d3d12;
    const root = halLayoutOf(info).d3d12.root;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = shaders.dispatch_info.dxil[0].bytes();
    const parsed = try dxil_container.parse(a, good);
    const dxil_part = parsed.part("DXIL").?;
    const psv_part = parsed.part("PSV0").?;
    const longer = try a.alloc(u8, good.len + 4);
    @memcpy(longer[0..good.len], good);
    var truncated_table: [dxil_container.header_size]u8 = @splat(0);
    truncated_table[0..4].* = dxil_container.magic;
    std.mem.writeInt(u32, truncated_table[24..28], dxil_container.header_size, .little);
    std.mem.writeInt(u32, truncated_table[28..32], 5, .little);
    truncated_table[dxil_container.digest_offset..][0..16].* = dxil_container.digest(&truncated_table);
    const refused = [_][]const u8{
        "DXBC",
        longer,
        try variantOf(a, good, .wrong_digest),
        try variantOf(a, good, .bypass),
        &truncated_table,
        try dxil_container.write(a, &.{.{ .code = "PSV0".*, .data = psv_part }}),
        try dxil_container.write(a, &.{ .{ .code = "DXIL".*, .data = "nope" }, .{ .code = "PSV0".*, .data = psv_part } }),
        try dxil_container.write(a, &.{.{ .code = "DXIL".*, .data = dxil_part }}),
        try dxil_container.write(a, &.{ .{ .code = "DXIL".*, .data = dxil_part }, .{ .code = "PSV0".*, .data = "nope" } }),
        shaders.vertex.dxil[0].bytes(),
        shaders.scale.dxil[0].bytes(),
    };
    const v = gpu.log.violations;
    for (refused, 1..) |bytes, k| {
        var desc: dc.D3D12_COMPUTE_PIPELINE_STATE_DESC = .{ .pRootSignature = root };
        desc.CS = .{ .pShaderBytecode = bytes.ptr, .BytecodeLength = bytes.len };
        var raw: ?*anyopaque = null;
        try t.expectEqual(d3d.E_INVALIDARG, d3d.invoke(dev.device, "CreateComputePipelineState", .{ &desc, &d3d.iid.ID3D12PipelineState, &raw }));
        try t.expectEqual(@as(u32, @intCast(k)), fake.seen.bad_shaders);
        try expectViolations(v, 1);
    }
    port.wgpuComputePipelineRelease(info);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a pipeline, group and buffer released while their dispatch runs live until it retires" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const out = rig.buffer(storage, 256);
    const p = pipeline(&rig, shaders.increment, null);
    const g = group(&rig, p, 0, &.{whole(0, out, 256)});
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    pass(enc, &.{.{ .pipeline = p, .groups = &.{g}, .count = .{ 4, 1, 1 } }});
    submit(&rig, enc);
    port.wgpuComputePipelineRelease(p);
    port.wgpuBindGroupRelease(g);
    port.wgpuBufferRelease(out);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 1), fake.seen.live_pipelines);
    fake.setCompleted(fake.seen.last_signal);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expectEqual(@as(i32, 0), fake.seen.live_pipelines);
    try noErrors(&rig);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a module of DXIL is a copy of its containers, and a pipeline that cannot be made is invalid with an out-of-memory error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const m = module(&rig, shaders.scale);
    const half = &object.cast(@import("../shader.zig").ShaderModule, m, "test").hal.?.d3d12;
    try t.expectEqual(@as(usize, 1), half.entries.len);
    try t.expectEqualSlices(u8, shaders.scale.dxil[0].bytes(), half.entries[0].bytes);
    try t.expect(half.entries[0].bytes.ptr != shaders.scale.dxil[0].container);
    port.wgpuShaderModuleRelease(m);
    fault.reset();
    defer fault.reset();
    fault.failDriver(.create_object, 0);
    const p = pipeline(&rig, shaders.dispatch_info, null);
    try t.expect(fault.driverInjected());
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    try t.expect(object.cast(pipeline_mod.ComputePipeline, p, "test").object.state() == .invalid);
    port.wgpuComputePipelineRelease(p);
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- failure sweeps

/// Every compute path once: a module, a pipeline with its derived layout, a group, a dispatch and its submission; every call may
/// fail and nothing may leak or crash.
fn sweepScenario(parent: std.mem.Allocator) !void {
    const dt = @import("../vulkan/driver_tests.zig");
    const process = c.WGPUCallbackMode_AllowProcessEvents;
    fake.reset(.{ .adapters = &.{.{ .name = "Arc" }} });
    const inst = try instance_mod.Instance.create(parent, false, fake.source(), .{});
    defer inst.releasePublic();
    var ar: dt.AdapterResult = .{};
    _ = inst.requestAdapter(&bt.d3d12_only, ar.info(process));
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
    const code = shaders.dispatch_info;
    var dxil: abi.WgzShaderSourceDXIL = .{ .chain = .{ .next = @constCast(&code.reflection.chain), .sType = abi.s_type_dxil }, .entry_count = code.dxil.len, .entries = code.dxil.ptr };
    const m = port.wgpuDeviceCreateShaderModule(dev, &.{ .nextInChain = &dxil.chain }) orelse return;
    defer port.wgpuShaderModuleRelease(m);
    const p = port.wgpuDeviceCreateComputePipeline(dev, &.{ .compute = .{ .module = m, .entryPoint = .{ .data = "main", .length = 4 } } }) orelse return;
    defer port.wgpuComputePipelineRelease(p);
    const buf = port.wgpuDeviceCreateBuffer(dev, &.{ .usage = storage, .size = 256 }) orelse return;
    defer port.wgpuBufferRelease(buf);
    const l = port.wgpuComputePipelineGetBindGroupLayout(p, 0) orelse return;
    defer port.wgpuBindGroupLayoutRelease(l);
    const entries = [_]c.WGPUBindGroupEntry{whole(0, buf, 256)};
    const g = port.wgpuDeviceCreateBindGroup(dev, &.{ .layout = l, .entryCount = 1, .entries = &entries }) orelse return;
    defer port.wgpuBindGroupRelease(g);
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    if (port.wgpuCommandEncoderBeginComputePass(enc, null)) |cp| {
        port.wgpuComputePassEncoderSetPipeline(cp, p);
        port.wgpuComputePassEncoderSetBindGroup(cp, 0, g, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(cp, 2, 1, 1);
        port.wgpuComputePassEncoderEnd(cp);
        port.wgpuComputePassEncoderRelease(cp);
    }
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);
    if (cb) |b| {
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{b});
        port.wgpuCommandBufferRelease(b);
    }
    _ = port.wgpuDevicePoll(dev, 1, null);
}

test "a host allocation failure at any point of the compute paths ends cleanly and leaks nothing" {
    const core_bt = @import("../vulkan/buffer_tests.zig");
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: core_bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        sweepScenario(failing.allocator()) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try fake.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 2000);
    }
    try t.expect(k > 20);
}

test "a driver failure at any creation of the compute paths ends cleanly and leaks nothing" {
    fault.reset();
    defer fault.reset();
    var k: u64 = 0;
    while (true) : (k += 1) {
        fault.reset();
        fault.failDriver(.create_object, k);
        try sweepScenario(std.heap.page_allocator);
        try fake.expectNothingLive();
        if (!fault.driverInjected()) break;
        try t.expect(k < 50);
    }
    try t.expect(k > 2);
}

// ---------------------------------------------------------------- what checks a container, measured

/// A container to make a pipeline of, as the emitter wrote it or with another digest. (A container whose bitcode is broken under a
/// right digest is not among them: measured on 10.0.26300, neither the runtime nor the debug layer looks at the bitcode then, and
/// the compiler behind it ends the process, WARP's at once and the Arc's with an access violation.)
const Variant = enum {
    intact,
    /// One byte of the digest flipped.
    wrong_digest,
    /// The BYPASS digest (`01` x 16) in place of the hash.
    bypass,
};

/// `bytes` with the digest `v` says.
fn variantOf(a: std.mem.Allocator, bytes: []const u8, v: Variant) ![]u8 {
    const out = try a.dupe(u8, bytes);
    const digest = out[dxil_container.digest_offset..][0..16];
    switch (v) {
        .intact => {},
        .wrong_digest => digest[3] ^= 0x40,
        .bypass => digest.* = fake.bypass_digest,
    }
    return out;
}

/// What making a compute pipeline answered, and how many errors the debug layer reported about it.
const Outcome = struct { hr: d3d.HRESULT, errors: u32 };

var layer_errors: u32 = 0;

/// A message sink that counts the debug layer's errors (and prints every message with `WGZ_D3D12_REPORT=1`) instead of logging
/// them, which would fail the test.
fn countErrors(level: std.log.Level, msg: []const u8) void {
    if (level == .err) layer_errors += 1;
    if (std.c.getenv("WGZ_D3D12_REPORT") != null) std.debug.print("  debug layer ({t}): {s}\n", .{ level, msg });
}

/// Makes a compute pipeline of `bytes` over `root` on `dev`, releases it, and takes the debug layer's messages about it.
fn outcomeOf(dev: *d3d_device.Device, root: *dc.ID3D12RootSignature, bytes: []const u8) Outcome {
    var desc: dc.D3D12_COMPUTE_PIPELINE_STATE_DESC = .{ .pRootSignature = root };
    desc.CS = .{ .pShaderBytecode = bytes.ptr, .BytecodeLength = bytes.len };
    var raw: ?*anyopaque = null;
    const hr = d3d.invoke(dev.device, "CreateComputePipelineState", .{ &desc, &d3d.iid.ID3D12PipelineState, &raw });
    if (raw) |p| d3d.release(@as(*dc.ID3D12PipelineState, @ptrCast(@alignCast(p))));
    const sink = d3d_device.message_sink;
    d3d_device.message_sink = countErrors;
    defer d3d_device.message_sink = sink;
    layer_errors = 0;
    dev.drainMessages();
    return .{ .hr = hr, .errors = layer_errors };
}

/// A compute shader of `f16` arithmetic, workgroup memory and stores of halves, bound as `dispatch_info` is: the emitter writes it
/// as shader model 6.2 with native 16-bit types.
const f16_compute =
    \\enable f16;
    \\@group(0) @binding(0) var<storage, read_write> out: array<f16>;
    \\var<workgroup> w: array<f16, 4>;
    \\@compute @workgroup_size(4) fn main(@builtin(local_invocation_index) i: u32) {
    \\  w[i] = f16(i) * 1.5h;
    \\  workgroupBarrier();
    \\  out[i] = w[3u - i] + 0.25h;
    \\}
;

test "a shader model 6.2 container of f16 code makes a pipeline on the GPU and on WARP, which report shader-f16 (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wgsl = @import("wgsl");
    const compiled = try wgsl.compile(a, .{ .path = "f16.wgsl", .text = f16_compute });
    const bytes = (try wgsl.dxil.emit(a, &compiled.module.?, .{})).entries[0].bytes;
    const program = try dxil_container.parseProgram((try dxil_container.parse(a, bytes)).part("DXIL").?);
    try t.expectEqual(dxil_container.Version{ .major = 6, .minor = 2 }, program.model);
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try rig.initOn(try instance_mod.createSystem(), options);
        defer rig.deinit();
        const p = pipeline(&rig, shaders.dispatch_info, null);
        defer port.wgpuComputePipelineRelease(p);
        const root = object.cast(pipeline_mod.ComputePipeline, p, "test").layout.?.hal.?.d3d12.root;
        const dev = &rig.result.devicePtr().hal.d3d12;
        const reported = dev.adapter.features().contains(.shader_f16);
        const got = outcomeOf(dev, root, bytes);
        if (std.c.getenv("WGZ_D3D12_REPORT") != null) std.debug.print("{s} ({s}): shader-f16 {s}, shader model 0x{x}, native 16-bit {}: HRESULT 0x{x:0>8}, {d} errors\n", .{ if (options.forceFallbackAdapter != 0) "WARP" else "the GPU", dev.adapter.desc.name(), if (reported) "reported" else "not reported", dev.adapter.desc.shader_model, dev.adapter.desc.native_16bit, @as(u32, @bitCast(got.hr)), got.errors });
        try t.expect(reported);
        try t.expectEqual(Outcome{ .hr = d3d.S_OK, .errors = 0 }, got);
    }
}

test "the runtime refuses a digest that is not the container's hash; the debug layer validates only a BYPASS container (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try rig.initOn(try instance_mod.createSystem(), options);
        defer rig.deinit();
        const p = pipeline(&rig, shaders.dispatch_info, null);
        defer port.wgpuComputePipelineRelease(p);
        const root = object.cast(pipeline_mod.ComputePipeline, p, "test").layout.?.hal.?.d3d12.root;
        const dev = &rig.result.devicePtr().hal.d3d12;
        const layer = dev.info_queue != null;
        var got: [3]Outcome = undefined;
        for (std.enums.values(Variant), &got) |v, *o| {
            o.* = outcomeOf(dev, root, try variantOf(arena.allocator(), shaders.dispatch_info.dxil[0].bytes(), v));
            if (std.c.getenv("WGZ_D3D12_REPORT") != null) std.debug.print("{s}, debug layer {s}: {t}: HRESULT 0x{x:0>8}, {d} errors\n", .{ if (options.forceFallbackAdapter != 0) "WARP" else "the GPU", if (layer) "on" else "off", v, @as(u32, @bitCast(o.hr)), o.errors });
        }
        try t.expectEqual(Outcome{ .hr = d3d.S_OK, .errors = 0 }, got[0]);
        // The runtime checks the digest, the debug layer or not ("Compute Shader is corrupt or in an unrecognized format").
        try t.expectEqual(Outcome{ .hr = d3d.E_INVALIDARG, .errors = @intFromBool(layer) }, got[1]);
        // A BYPASS container is the only one the debug layer validates. Its validator knows versions to 1.9 only, so it refuses
        // the emitter's `dx.valver` 1.10, but reports and does not refuse. (Whether the runtime takes BYPASS is its version's: the
        // in-box runtime of 10.0.26300 does.)
        if (layer) try t.expect(got[2].errors >= 1);
    }
}
