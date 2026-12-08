//! The binding model on the D3D12 backend, through the exported `wgpu*` functions: bind group layouts, pipeline layouts as root
//! signatures, samplers, and bind groups of every kind of binding written into the device's shader-visible heaps. The scenarios run
//! on `fake_d3d12.zig` and, on Windows, on the system's D3D12 on the GPU and on WARP with the debug layer on, which checks each
//! root signature and descriptor; the fake also checks what D3D12 leaves to the application (a table set from a heap that is not
//! bound, or from a range freed and written again before it executes). On Windows a compute shader measures what reads past a
//! constant-buffer view and past raw buffer views give (`fixtures/oob.hlsl`). The core's layout and bind group rules are the core's,
//! tested once (`layout.zig`, `bind_group.zig`).
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const hal = @import("../hal.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const layout_mod = @import("../layout.zig");
const bind_group_mod = @import("../bind_group.zig");
const buffer_mod = @import("../buffer.zig");
const gpu = @import("../fake/gpu.zig");
const fake = @import("fake_d3d12.zig");
const bt = @import("buffer_tests.zig");
const sync = @import("sync.zig");
const commands = @import("commands.zig");

const t = std.testing;
const dc = d3d.c;
const Rig = bt.Rig;

const compute = c.WGPUShaderStage_Compute;
const fragment = c.WGPUShaderStage_Fragment;
const undefined_u32: u32 = std.math.maxInt(u32);

// ---------------------------------------------------------------- helpers

fn bufferEntry(binding: u32, kind: c.WGPUBufferBindingType) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = compute, .buffer = .{ .type = kind } };
}

fn samplerEntry(binding: u32) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = fragment, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } };
}

fn textureEntry(binding: u32, dimension: c.WGPUTextureViewDimension, sample: c.WGPUTextureSampleType) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = fragment, .texture = .{ .sampleType = sample, .viewDimension = dimension } };
}

fn storageTextureEntry(binding: u32, dimension: c.WGPUTextureViewDimension) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = compute, .storageTexture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_RGBA8Unorm, .viewDimension = dimension } };
}

fn groupLayout(rig: *Rig, entries: []const c.WGPUBindGroupLayoutEntry) c.WGPUBindGroupLayout {
    return port.wgpuDeviceCreateBindGroupLayout(rig.dev, &.{ .entryCount = entries.len, .entries = entries.ptr });
}

fn pipelineLayout(rig: *Rig, groups: []const c.WGPUBindGroupLayout) c.WGPUPipelineLayout {
    return port.wgpuDeviceCreatePipelineLayout(rig.dev, &.{ .bindGroupLayoutCount = groups.len, .bindGroupLayouts = groups.ptr });
}

fn group(rig: *Rig, l: c.WGPUBindGroupLayout, entries: []const c.WGPUBindGroupEntry) c.WGPUBindGroup {
    return port.wgpuDeviceCreateBindGroup(rig.dev, &.{ .layout = l, .entryCount = entries.len, .entries = entries.ptr });
}

fn samplerOf(rig: *Rig, lod_max: f32) c.WGPUSampler {
    return port.wgpuDeviceCreateSampler(rig.dev, &.{ .lodMaxClamp = lod_max, .maxAnisotropy = 1, .magFilter = c.WGPUFilterMode_Linear });
}

fn textureOf(rig: *Rig, dimension: c.WGPUTextureDimension, layers: u32, f: c.WGPUTextureFormat, usage: u64) c.WGPUTexture {
    return port.wgpuDeviceCreateTexture(rig.dev, &.{ .usage = usage, .dimension = dimension, .size = .{ .width = 8, .height = 8, .depthOrArrayLayers = layers }, .format = f, .mipLevelCount = 2, .sampleCount = 1 });
}

fn viewOf(tex: c.WGPUTexture, dimension: c.WGPUTextureViewDimension, base_layer: u32, layers: u32, aspect: c.WGPUTextureAspect) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, &.{ .dimension = dimension, .baseArrayLayer = base_layer, .arrayLayerCount = layers, .mipLevelCount = undefined_u32, .aspect = aspect });
}

/// A storage view: one mip, the second.
fn storageViewOf(tex: c.WGPUTexture, dimension: c.WGPUTextureViewDimension, base_layer: u32, layers: u32) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, &.{ .dimension = dimension, .baseArrayLayer = base_layer, .arrayLayerCount = layers, .baseMipLevel = 1, .mipLevelCount = 1, .aspect = c.WGPUTextureAspect_All });
}

/// Fails, saying why, if the device reported an error.
fn noErrors(rig: *Rig) !void {
    if (rig.result.errors != 0) std.debug.print("device error: {s}\n", .{rig.result.error_text[0..rig.result.error_len]});
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

fn halLayout(l: c.WGPUPipelineLayout) *const hal.PipelineLayout {
    return &object.cast(layout_mod.PipelineLayout, l, "test").hal.?;
}

fn halGroup(g: c.WGPUBindGroup) *const hal.BindGroup {
    return &object.cast(bind_group_mod.BindGroup, g, "test").hal.?;
}

// ---------------------------------------------------------------- scenarios on every device

/// Layouts of every kind of binding, over several groups (one empty), make a pipeline layout whose root signature D3D12 takes.
fn layouts(rig: *Rig) !void {
    const a = groupLayout(rig, &.{ bufferEntry(0, c.WGPUBufferBindingType_Uniform), samplerEntry(1), bufferEntry(3, c.WGPUBufferBindingType_Storage), textureEntry(4, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Float) });
    defer port.wgpuBindGroupLayoutRelease(a);
    const empty = groupLayout(rig, &.{});
    defer port.wgpuBindGroupLayoutRelease(empty);
    const b = groupLayout(rig, &.{ bufferEntry(2, c.WGPUBufferBindingType_ReadOnlyStorage), storageTextureEntry(5, c.WGPUTextureViewDimension_2D), samplerEntry(0) });
    defer port.wgpuBindGroupLayoutRelease(b);
    const pl = pipelineLayout(rig, &.{ a, empty, b });
    defer port.wgpuPipelineLayoutRelease(pl);
    const none = pipelineLayout(rig, &.{});
    defer port.wgpuPipelineLayoutRelease(none);
    try noErrors(rig);
    const tables = halLayout(pl).d3d12.groups;
    try t.expect(tables[0].views != null and tables[0].samplers != null);
    try t.expect(tables[1].views == null and tables[1].samplers == null);
    try t.expectEqual(@as(u8, 4), halLayout(pl).d3d12.system);
    try t.expectEqual(@as(u8, 0), halLayout(none).d3d12.system);
}

/// Groups of every kind of binding: uniform, storage and read-only storage buffers at offsets; sampled views of a 2D texture, a
/// layer of an array, a cube, a 3D texture, a depth texture and the stencil of a combined one; storage textures; samplers.
fn bindGroups(rig: *Rig) !void {
    const buf = rig.buffer(c.WGPUBufferUsage_Uniform | c.WGPUBufferUsage_Storage, 4096);
    defer port.wgpuBufferRelease(buf);
    const ro = rig.buffer(c.WGPUBufferUsage_Storage, 1024);
    defer port.wgpuBufferRelease(ro);
    const sampled = c.WGPUTextureUsage_TextureBinding;
    const flat = textureOf(rig, c.WGPUTextureDimension_2D, 1, c.WGPUTextureFormat_RGBA8Unorm, sampled | c.WGPUTextureUsage_StorageBinding);
    defer port.wgpuTextureRelease(flat);
    const arr = textureOf(rig, c.WGPUTextureDimension_2D, 6, c.WGPUTextureFormat_RGBA8Unorm, sampled | c.WGPUTextureUsage_StorageBinding);
    defer port.wgpuTextureRelease(arr);
    const vol = textureOf(rig, c.WGPUTextureDimension_3D, 4, c.WGPUTextureFormat_RGBA8Unorm, sampled);
    defer port.wgpuTextureRelease(vol);
    const depth = textureOf(rig, c.WGPUTextureDimension_2D, 1, c.WGPUTextureFormat_Depth32Float, sampled);
    defer port.wgpuTextureRelease(depth);
    const ds = textureOf(rig, c.WGPUTextureDimension_2D, 1, c.WGPUTextureFormat_Depth24PlusStencil8, sampled);
    defer port.wgpuTextureRelease(ds);
    const all = c.WGPUTextureAspect_All;
    const views = [_]c.WGPUTextureView{
        viewOf(flat, c.WGPUTextureViewDimension_2D, 0, 1, all),
        viewOf(arr, c.WGPUTextureViewDimension_2D, 3, 1, all),
        viewOf(arr, c.WGPUTextureViewDimension_Cube, 0, 6, all),
        viewOf(vol, c.WGPUTextureViewDimension_3D, 0, 1, all),
        viewOf(depth, c.WGPUTextureViewDimension_2D, 0, 1, all),
        viewOf(ds, c.WGPUTextureViewDimension_2D, 0, 1, c.WGPUTextureAspect_StencilOnly),
        viewOf(flat, c.WGPUTextureViewDimension_2D, 0, 1, all),
        storageViewOf(arr, c.WGPUTextureViewDimension_2DArray, 1, 4),
    };
    defer for (views) |v| port.wgpuTextureViewRelease(v);
    for (views) |v| try t.expect(object.cast(@import("../texture.zig").TextureView, v, "test").object.state() == .valid);
    const s1 = samplerOf(rig, 32);
    defer port.wgpuSamplerRelease(s1);
    const s2 = samplerOf(rig, 4);
    defer port.wgpuSamplerRelease(s2);
    const entries = [_]c.WGPUBindGroupLayoutEntry{
        bufferEntry(0, c.WGPUBufferBindingType_Uniform),
        bufferEntry(1, c.WGPUBufferBindingType_Storage),
        bufferEntry(2, c.WGPUBufferBindingType_ReadOnlyStorage),
        textureEntry(3, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Float),
        textureEntry(4, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Float),
        textureEntry(5, c.WGPUTextureViewDimension_Cube, c.WGPUTextureSampleType_Float),
        textureEntry(6, c.WGPUTextureViewDimension_3D, c.WGPUTextureSampleType_Float),
        textureEntry(7, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Depth),
        textureEntry(8, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Uint),
        storageTextureEntry(9, c.WGPUTextureViewDimension_2D),
        storageTextureEntry(10, c.WGPUTextureViewDimension_2DArray),
        samplerEntry(11),
        samplerEntry(12),
    };
    const l = groupLayout(rig, &entries);
    defer port.wgpuBindGroupLayoutRelease(l);
    const bound = [_]c.WGPUBindGroupEntry{
        .{ .binding = 0, .buffer = buf, .offset = 256, .size = 100 },
        .{ .binding = 1, .buffer = buf, .offset = 1024, .size = 512 },
        .{ .binding = 2, .buffer = ro, .offset = 256, .size = 64 },
        .{ .binding = 3, .textureView = views[0] },
        .{ .binding = 4, .textureView = views[1] },
        .{ .binding = 5, .textureView = views[2] },
        .{ .binding = 6, .textureView = views[3] },
        .{ .binding = 7, .textureView = views[4] },
        .{ .binding = 8, .textureView = views[5] },
        .{ .binding = 9, .textureView = storageViewOf(flat, c.WGPUTextureViewDimension_2D, 0, 1) },
        .{ .binding = 10, .textureView = views[7] },
        .{ .binding = 11, .sampler = s1 },
        .{ .binding = 12, .sampler = s2 },
    };
    defer port.wgpuTextureViewRelease(bound[9].textureView);
    const g = group(rig, l, &bound);
    defer port.wgpuBindGroupRelease(g);
    // A second group of the same samplers shares their table.
    const sl = groupLayout(rig, &.{ samplerEntry(0), samplerEntry(1) });
    defer port.wgpuBindGroupLayoutRelease(sl);
    const g2 = group(rig, sl, &.{ .{ .binding = 0, .sampler = s1 }, .{ .binding = 1, .sampler = s2 } });
    defer port.wgpuBindGroupRelease(g2);
    try noErrors(rig);
    try t.expectEqual(halGroup(g).d3d12.samplers.?, halGroup(g2).d3d12.samplers.?);
    try t.expectEqual(@as(u32, 11), halGroup(g).d3d12.view_count);
}

/// A texture of `dimension` (`width` by `height` by `layers`), one mip, `samples` samples.
fn plainTexture(rig: *Rig, dimension: c.WGPUTextureDimension, width: u32, height: u32, layers: u32, f: c.WGPUTextureFormat, samples: u32, usage: u64) c.WGPUTexture {
    return port.wgpuDeviceCreateTexture(rig.dev, &.{ .usage = usage, .dimension = dimension, .size = .{ .width = width, .height = height, .depthOrArrayLayers = layers }, .format = f, .mipLevelCount = 1, .sampleCount = samples });
}

/// Groups of the view dimensions `bindGroups` leaves out: sampled 1D, multisampled, cube-array and `depth16unorm` views, and 1D and
/// 3D storage views.
fn moreViews(rig: *Rig) !void {
    const sampled = c.WGPUTextureUsage_TextureBinding;
    const storage = c.WGPUTextureUsage_StorageBinding;
    const rgba8 = c.WGPUTextureFormat_RGBA8Unorm;
    const line = plainTexture(rig, c.WGPUTextureDimension_1D, 8, 1, 1, rgba8, 1, sampled | storage);
    defer port.wgpuTextureRelease(line);
    const ms = plainTexture(rig, c.WGPUTextureDimension_2D, 8, 8, 1, rgba8, 4, sampled | c.WGPUTextureUsage_RenderAttachment);
    defer port.wgpuTextureRelease(ms);
    const cubes = plainTexture(rig, c.WGPUTextureDimension_2D, 8, 8, 12, rgba8, 1, sampled);
    defer port.wgpuTextureRelease(cubes);
    const d16 = plainTexture(rig, c.WGPUTextureDimension_2D, 8, 8, 1, c.WGPUTextureFormat_Depth16Unorm, 1, sampled);
    defer port.wgpuTextureRelease(d16);
    const vol = plainTexture(rig, c.WGPUTextureDimension_3D, 8, 8, 4, rgba8, 1, storage);
    defer port.wgpuTextureRelease(vol);
    const all = c.WGPUTextureAspect_All;
    const views = [_]c.WGPUTextureView{
        port.wgpuTextureCreateView(line, null),
        port.wgpuTextureCreateView(ms, null),
        viewOf(cubes, c.WGPUTextureViewDimension_CubeArray, 0, 12, all),
        port.wgpuTextureCreateView(d16, null),
        port.wgpuTextureCreateView(line, null),
        port.wgpuTextureCreateView(vol, null),
    };
    defer for (views) |v| port.wgpuTextureViewRelease(v);
    var ms_entry = textureEntry(1, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_UnfilterableFloat);
    ms_entry.texture.multisampled = 1;
    const entries = [_]c.WGPUBindGroupLayoutEntry{
        textureEntry(0, c.WGPUTextureViewDimension_1D, c.WGPUTextureSampleType_Float),
        ms_entry,
        textureEntry(2, c.WGPUTextureViewDimension_CubeArray, c.WGPUTextureSampleType_Float),
        textureEntry(3, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Depth),
        storageTextureEntry(4, c.WGPUTextureViewDimension_1D),
        storageTextureEntry(5, c.WGPUTextureViewDimension_3D),
    };
    const l = groupLayout(rig, &entries);
    defer port.wgpuBindGroupLayoutRelease(l);
    var bound: [views.len]c.WGPUBindGroupEntry = undefined;
    for (&bound, views, 0..) |*b, v, i| b.* = .{ .binding = @intCast(i), .textureView = v };
    const g = group(rig, l, &bound);
    defer port.wgpuBindGroupRelease(g);
    try noErrors(rig);
    try t.expectEqual(@as(u32, views.len), halGroup(g).d3d12.view_count);
}

/// Binding arrays: a range of the array's count in the root signature, and a group that binds some elements, whose others are
/// null views and the default sampler.
fn bindingArrays(rig: *Rig) !void {
    const entries = [_]c.WGPUBindGroupLayoutEntry{
        .{ .binding = 0, .visibility = fragment, .bindingArraySize = 4, .texture = .{ .sampleType = c.WGPUTextureSampleType_Float, .viewDimension = c.WGPUTextureViewDimension_2D } },
        .{ .binding = 4, .visibility = fragment, .bindingArraySize = 2, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } },
        bufferEntry(6, c.WGPUBufferBindingType_Uniform),
    };
    const l = groupLayout(rig, &entries);
    defer port.wgpuBindGroupLayoutRelease(l);
    const pl = pipelineLayout(rig, &.{l});
    defer port.wgpuPipelineLayoutRelease(pl);
    const buf = rig.buffer(c.WGPUBufferUsage_Uniform, 256);
    defer port.wgpuBufferRelease(buf);
    const tex = textureOf(rig, c.WGPUTextureDimension_2D, 1, c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureUsage_TextureBinding);
    defer port.wgpuTextureRelease(tex);
    const v = viewOf(tex, c.WGPUTextureViewDimension_2D, 0, 1, c.WGPUTextureAspect_All);
    defer port.wgpuTextureViewRelease(v);
    const s = samplerOf(rig, 32);
    defer port.wgpuSamplerRelease(s);
    const g = group(rig, l, &.{ .{ .binding = 2, .textureView = v }, .{ .binding = 6, .buffer = buf, .size = 256 }, .{ .binding = 5, .sampler = s } });
    defer port.wgpuBindGroupRelease(g);
    const empty = group(rig, l, &.{.{ .binding = 6, .buffer = buf, .size = 256 }});
    defer port.wgpuBindGroupRelease(empty);
    try noErrors(rig);
    try t.expectEqual(@as(u32, 5), halGroup(g).d3d12.view_count);
    const tables = halLayout(pl).d3d12.groups[0];
    try t.expect(tables.views != null and tables.samplers != null);
}

const scenarios = .{ layouts, bindGroups, moreViews, bindingArrays };

test "layouts and bind groups on the fake: root signatures, every kind of binding, shared sampler tables" {
    inline for (scenarios) |s| {
        var rig: Rig = undefined;
        try rig.init(.{});
        try s(&rig);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "on the fake, a binding array's unbound elements are null views, the root signature has its registers, and a shader's fit" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try bindingArrays(&rig);
    // Three unbound textures in the first group, four in the second.
    try t.expectEqual(@as(u32, 7), fake.seen.null_views);
    rig.deinit();
    try fake.expectNothingLive();
}

test "layouts and bind groups on the system's D3D12, on the GPU and on WARP (skips off Windows)" {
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

test "samplers of one description share it, and groups free their ranges and tables when they go" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const dev = &rig.result.devicePtr().hal.d3d12;
    const a = samplerOf(&rig, 32);
    const b = samplerOf(&rig, 32);
    const other = samplerOf(&rig, 8);
    try t.expectEqual(@as(usize, 2), dev.sampler_cache.live());
    const buf = rig.buffer(c.WGPUBufferUsage_Storage, 256);
    const l = groupLayout(&rig, &.{ bufferEntry(0, c.WGPUBufferBindingType_Storage), samplerEntry(1) });
    const views_free = dev.views.slots.freeCount();
    const samplers_free = dev.sampler_heap.slots.freeCount();
    const g1 = group(&rig, l, &.{ .{ .binding = 0, .buffer = buf, .size = 256 }, .{ .binding = 1, .sampler = a } });
    // `b` has `a`'s description, so its group shares `a`'s table.
    const g2 = group(&rig, l, &.{ .{ .binding = 0, .buffer = buf, .size = 256 }, .{ .binding = 1, .sampler = b } });
    const g3 = group(&rig, l, &.{ .{ .binding = 0, .buffer = buf, .size = 256 }, .{ .binding = 1, .sampler = other } });
    try t.expectEqual(views_free - 3, dev.views.slots.freeCount());
    try t.expectEqual(samplers_free - 2, dev.sampler_heap.slots.freeCount());
    try t.expectEqual(halGroup(g1).d3d12.samplers.?, halGroup(g2).d3d12.samplers.?);
    for ([_]c.WGPUBindGroup{ g1, g2, g3 }) |g| port.wgpuBindGroupRelease(g);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    try t.expectEqual(views_free, dev.views.slots.freeCount());
    try t.expectEqual(samplers_free, dev.sampler_heap.slots.freeCount());
    for ([_]c.WGPUSampler{ a, b, other }) |s| port.wgpuSamplerRelease(s);
    try t.expectEqual(@as(usize, 0), dev.sampler_cache.live());
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuBufferRelease(buf);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a full sampler heap fails a group with an out-of-memory error, and the group after a free one works" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const l = groupLayout(&rig, &.{samplerEntry(0)});
    var samplers: [2049]c.WGPUSampler = undefined;
    var gs: [2049]c.WGPUBindGroup = undefined;
    for (&samplers, &gs, 0..) |*s, *g, i| {
        s.* = samplerOf(&rig, @floatFromInt(i + 1));
        g.* = group(&rig, l, &.{.{ .binding = 0, .sampler = s.* }});
    }
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    try t.expect(std.mem.indexOf(u8, rig.result.error_text[0..rig.result.error_len], "PoolFull") != null);
    port.wgpuBindGroupRelease(gs[0]);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    const again = group(&rig, l, &.{.{ .binding = 0, .sampler = samplers[2048] }});
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    port.wgpuBindGroupRelease(again);
    for (gs[1..]) |g| port.wgpuBindGroupRelease(g);
    for (samplers) |s| port.wgpuSamplerRelease(s);
    port.wgpuBindGroupLayoutRelease(l);
    rig.deinit();
    try fake.expectNothingLive();
}

/// A list on `rig`'s device with `pl`'s root signature set for dispatches.
fn listWith(rig: *Rig, pl: c.WGPUPipelineLayout) !hal.Commands {
    const dev = &rig.result.devicePtr().hal;
    const cmd = try dev.d3d12.beginCommands();
    d3d.invoke(cmd.list, "SetComputeRootSignature", .{halLayout(pl).d3d12.root});
    return .{ .d3d12 = cmd };
}

/// Closes and executes `cmd` on its own, then waits for the queue.
fn execute(rig: *Rig, cmd: hal.Commands) !void {
    const dev = &rig.result.devicePtr().hal.d3d12;
    try d3d.call(cmd.d3d12.list, "Close", .{});
    cmd.d3d12.open = false;
    const one = [1][*c]dc.ID3D12CommandList{@ptrCast(cmd.d3d12.list)};
    try d3d.call(dev.queue, "ExecuteCommandLists", .{ @as(dc.UINT, 1), &one });
    try dev.waitQueue();
    dev.recycleCommands(cmd.d3d12);
}

test "binding a group sets its tables from the heaps bound in every list, and the fake refuses a heap not bound or a range written again" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const dev = &rig.result.devicePtr().hal;
    const buf = rig.buffer(c.WGPUBufferUsage_Uniform, 256);
    const s = samplerOf(&rig, 32);
    const l = groupLayout(&rig, &.{ bufferEntry(0, c.WGPUBufferBindingType_Uniform), samplerEntry(1) });
    const pl = pipelineLayout(&rig, &.{l});
    const g = group(&rig, l, &.{ .{ .binding = 0, .buffer = buf, .size = 256 }, .{ .binding = 1, .sampler = s } });
    try noErrors(&rig);

    // Bound as it should be: both tables, from the heaps the list has.
    var cmd = try listWith(&rig, pl);
    dev.bindGroup(cmd, true, halLayout(pl), 0, halGroup(g));
    try execute(&rig, cmd);
    try t.expectEqual(@as(u32, 2), fake.seen.tables_set);
    try t.expectEqual(@as(u32, 0), gpu.log.violations);

    // A list whose heaps were unbound: the fake refuses the tables.
    cmd = try listWith(&rig, pl);
    d3d.invoke(cmd.d3d12.list, "SetDescriptorHeaps", .{ @as(dc.UINT, 0), null });
    dev.bindGroup(cmd, true, halLayout(pl), 0, halGroup(g));
    try t.expectEqual(@as(u32, 2), fake.seen.unbound_tables);
    try execute(&rig, cmd);

    // A group freed and its range written again by another before the list runs: the fake finds the table stale.
    cmd = try listWith(&rig, pl);
    dev.bindGroup(cmd, true, halLayout(pl), 0, halGroup(g));
    port.wgpuBindGroupRelease(g);
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    const other = rig.buffer(c.WGPUBufferUsage_Uniform, 256);
    const g2 = group(&rig, l, &.{ .{ .binding = 0, .buffer = other, .size = 256 }, .{ .binding = 1, .sampler = s } });
    try execute(&rig, cmd);
    try t.expect(fake.seen.stale_tables >= 1);
    try t.expect(gpu.log.violations >= 2);
    gpu.log.violations = 0; // seen; the teardown checks for others

    port.wgpuBindGroupRelease(g2);
    port.wgpuBufferRelease(other);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuSamplerRelease(s);
    port.wgpuBufferRelease(buf);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a root signature that cannot be made makes an invalid pipeline layout with an out-of-memory error" {
    var rig: Rig = undefined;
    try rig.init(.{ .fail_method = "CreateRootSignature" });
    const l = groupLayout(&rig, &.{samplerEntry(0)});
    const pl = pipelineLayout(&rig, &.{l});
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    port.wgpuPipelineLayoutRelease(pl);
    fault.reset();
    defer fault.reset();
    fault.failDriver(.create_object, 0);
    const again = pipelineLayout(&rig, &.{l});
    try t.expect(fault.driverInjected());
    try t.expectEqual(@as(usize, 2), rig.result.errors);
    port.wgpuPipelineLayoutRelease(again);
    port.wgpuBindGroupLayoutRelease(l);
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- failure sweeps

/// Every binding path once: a sampler, a layout of each kind of binding, a pipeline layout, and a group of them; every call may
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
    const s = port.wgpuDeviceCreateSampler(dev, &.{ .lodMaxClamp = 32, .maxAnisotropy = 1 }) orelse return;
    defer port.wgpuSamplerRelease(s);
    const buf = port.wgpuDeviceCreateBuffer(dev, &.{ .usage = c.WGPUBufferUsage_Uniform, .size = 256 }) orelse return;
    defer port.wgpuBufferRelease(buf);
    const tex = port.wgpuDeviceCreateTexture(dev, &.{ .usage = c.WGPUTextureUsage_TextureBinding, .dimension = c.WGPUTextureDimension_2D, .size = .{ .width = 4, .height = 4, .depthOrArrayLayers = 1 }, .format = c.WGPUTextureFormat_RGBA8Unorm, .mipLevelCount = 1, .sampleCount = 1 }) orelse return;
    defer port.wgpuTextureRelease(tex);
    const view = port.wgpuTextureCreateView(tex, null) orelse return;
    defer port.wgpuTextureViewRelease(view);
    const entries = [_]c.WGPUBindGroupLayoutEntry{ bufferEntry(0, c.WGPUBufferBindingType_Uniform), samplerEntry(1), textureEntry(2, c.WGPUTextureViewDimension_2D, c.WGPUTextureSampleType_Float) };
    const l = port.wgpuDeviceCreateBindGroupLayout(dev, &.{ .entryCount = entries.len, .entries = &entries }) orelse return;
    defer port.wgpuBindGroupLayoutRelease(l);
    const pl = port.wgpuDeviceCreatePipelineLayout(dev, &.{ .bindGroupLayoutCount = 1, .bindGroupLayouts = &l }) orelse return;
    defer port.wgpuPipelineLayoutRelease(pl);
    const bound = [_]c.WGPUBindGroupEntry{ .{ .binding = 0, .buffer = buf, .size = 256 }, .{ .binding = 1, .sampler = s }, .{ .binding = 2, .textureView = view } };
    const g = port.wgpuDeviceCreateBindGroup(dev, &.{ .layout = l, .entryCount = bound.len, .entries = &bound }) orelse return;
    port.wgpuBindGroupRelease(g);
    _ = port.wgpuDevicePoll(dev, 1, null);
}

test "a host allocation failure at any point of the binding paths ends cleanly and leaks nothing" {
    const core_bt = @import("../vulkan/buffer_tests.zig");
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: core_bt.FailOnce = .{ .backing = t.allocator, .fail_at = k };
        sweepScenario(failing.allocator()) catch |e| try t.expectEqual(error.OutOfMemory, e);
        try fake.expectNothingLive();
        if (!failing.failed) break;
        try t.expect(k < 900);
    }
    try t.expect(k > 20);
}

test "a driver failure at any creation of the binding paths ends cleanly and leaks nothing" {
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

// ---------------------------------------------------------------- out-of-bounds reads, measured

/// `fixtures/oob.hlsl`, built with the pinned DXC.
const oob_shader = @embedFile("fixtures/oob.dxil");

/// Fills a mapped-at-creation buffer of `usage` with `fill`, then `words` at their byte offsets.
fn filledWith(rig: *Rig, usage: u64, size: usize, fill: u8, words: []const [2]u32) c.WGPUBuffer {
    const d: c.WGPUBufferDescriptor = .{ .usage = usage, .size = size, .mappedAtCreation = 1 };
    const b = port.wgpuDeviceCreateBuffer(rig.dev, &d);
    const p: [*]u8 = @ptrCast(port.wgpuBufferGetMappedRange(b, 0, size).?);
    @memset(p[0..size], fill);
    for (words) |w| std.mem.writeInt(u32, p[w[0]..][0..4], w[1], .little);
    port.wgpuBufferUnmap(b);
    return b;
}

/// Runs `oob.hlsl` over views smaller than their buffers, whose bytes past each view are not zero, and returns its six words: what
/// reads 384 bytes past a 256-byte constant-buffer view, and past 64-byte raw SRV and UAV views, gave, then three reads inside.
fn measureOutOfBounds(rig: *Rig) ![6]u32 {
    const cb = filledWith(rig, c.WGPUBufferUsage_Uniform, 4096, 0xAB, &.{ .{ 0, 40 }, .{ 20, 0x1111 } });
    defer port.wgpuBufferRelease(cb);
    const srv = filledWith(rig, c.WGPUBufferUsage_Storage, 4096, 0xCD, &.{.{ 260, 0x2222 }});
    defer port.wgpuBufferRelease(srv);
    const uav = filledWith(rig, c.WGPUBufferUsage_Storage, 4096, 0xEF, &.{.{ 260, 0x3333 }});
    defer port.wgpuBufferRelease(uav);
    const out = rig.buffer(c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_CopySrc, 256);
    defer port.wgpuBufferRelease(out);
    const rb = rig.buffer(c.WGPUBufferUsage_MapRead | c.WGPUBufferUsage_CopyDst, 256);
    defer port.wgpuBufferRelease(rb);
    const l = groupLayout(rig, &.{ bufferEntry(0, c.WGPUBufferBindingType_Uniform), bufferEntry(1, c.WGPUBufferBindingType_ReadOnlyStorage), bufferEntry(2, c.WGPUBufferBindingType_Storage), bufferEntry(3, c.WGPUBufferBindingType_Storage) });
    defer port.wgpuBindGroupLayoutRelease(l);
    const pl = pipelineLayout(rig, &.{l});
    defer port.wgpuPipelineLayoutRelease(pl);
    const g = group(rig, l, &.{
        .{ .binding = 0, .buffer = cb, .offset = 0, .size = 256 },
        .{ .binding = 1, .buffer = srv, .offset = 256, .size = 64 },
        .{ .binding = 2, .buffer = uav, .offset = 256, .size = 64 },
        .{ .binding = 3, .buffer = out, .offset = 0, .size = 256 },
    });
    defer port.wgpuBindGroupRelease(g);
    try noErrors(rig);
    _ = port.wgpuDevicePoll(rig.dev, 1, null); // the uploads and zero-fills are done

    const dev = &rig.result.devicePtr().hal.d3d12;
    var pso_desc: dc.D3D12_COMPUTE_PIPELINE_STATE_DESC = .{ .pRootSignature = halLayout(pl).d3d12.root };
    pso_desc.CS = .{ .pShaderBytecode = oob_shader.ptr, .BytecodeLength = oob_shader.len };
    var raw: ?*anyopaque = null;
    try d3d.call(dev.device, "CreateComputePipelineState", .{ &pso_desc, &d3d.iid.ID3D12PipelineState, &raw });
    const pso: *dc.ID3D12PipelineState = @ptrCast(@alignCast(raw.?));
    defer d3d.release(pso);

    const half = struct {
        fn of(b: c.WGPUBuffer) *const @import("buffer.zig").Buffer {
            return &object.cast(buffer_mod.Buffer, b, "test").hal.?.d3d12;
        }
    }.of;
    const cmd = try listWith(rig, pl);
    const list = cmd.d3d12.list;
    var barriers: [5]dc.D3D12_RESOURCE_BARRIER = undefined;
    var n: u32 = 0;
    const uses = [_]struct { c.WGPUBuffer, @import("../state.zig").Usage }{ .{ cb, .uniform_compute }, .{ srv, .storage_read_compute }, .{ uav, .storage_write_compute }, .{ out, .storage_write_compute } };
    for (uses) |u| if (half(u[0]).step(cmd.d3d12.epoch, u[1])) |b| {
        barriers[n] = commands.resourceBarrier(b, half(u[0]).resource, sync.all_subresources);
        n += 1;
    };
    if (n != 0) d3d.invoke(list, "ResourceBarrier", .{ n, &barriers });
    d3d.invoke(list, "SetPipelineState", .{pso});
    dev.bindGroup(cmd.d3d12, true, halLayout(pl), 0, halGroup(g));
    d3d.invoke(list, "Dispatch", .{ @as(dc.UINT, 1), @as(dc.UINT, 1), @as(dc.UINT, 1) });
    const step = half(out).step(cmd.d3d12.epoch, .copy_src).?;
    const to_copy = commands.resourceBarrier(step, half(out).resource, sync.all_subresources);
    d3d.invoke(list, "ResourceBarrier", .{ @as(dc.UINT, 1), &to_copy });
    d3d.invoke(list, "CopyBufferRegion", .{ half(rb).resource, @as(u64, 0), half(out).resource, @as(u64, 0), @as(u64, 256) });
    try execute(rig, cmd);
    var words: [6]u32 = undefined;
    const bytes = half(rb).bytes.?;
    for (&words, 0..) |*w, i| w.* = std.mem.readInt(u32, bytes[i * 4 ..][0..4], .little);
    return words;
}

test "reads past a constant-buffer view and past raw SRV and UAV views give zero, on the GPU and on WARP (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        var rig: Rig = undefined;
        try rig.initOn(try instance_mod.createSystem(), options);
        defer rig.deinit();
        const words = try measureOutOfBounds(&rig);
        if (std.c.getenv("WGZ_D3D12_REPORT") != null) std.debug.print("out of bounds on {s}: CBV 0x{x}, SRV 0x{x}, UAV 0x{x}; inside 0x{x} 0x{x} 0x{x}\n", .{ if (options.forceFallbackAdapter != 0) "WARP" else "the GPU", words[0], words[1], words[2], words[3], words[4], words[5] });
        try t.expectEqualSlices(u32, &.{ 0x1111, 0x2222, 0x3333 }, words[3..]);
        try t.expectEqualSlices(u32, &.{ 0, 0, 0 }, words[0..3]);
    }
}
