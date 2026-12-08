//! Sampled and storage textures and samplers in bind groups (slice c4), through the exported `wgpu*` functions against
//! `fake_vk.zig`: the descriptors a group writes and the layouts they name, the checks of a bind group's entries against its
//! layout, the sample pair check at pipeline creation, the zero-fill of what a shader may read, and the barriers and layouts of a
//! dispatch or a pass that binds textures. The fake checks every descriptor against the layout the image is in when a draw or
//! dispatch reads it, so a mismatch is a violation that fails the rig's teardown.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const ct = @import("compute_tests.zig");
const rt = @import("render_tests.zig");
const bind_group_mod = @import("../bind_group.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const compute = ct.compute;
const fragment = c.WGPUShaderStage_Fragment;

const rgba8 = tt.rgba8;
const r32f = c.WGPUTextureFormat_R32Float;
const binding_usage = c.WGPUTextureUsage_TextureBinding;
const storage_usage = c.WGPUTextureUsage_StorageBinding;
const dim2d = c.WGPUTextureViewDimension_2D;

// ---------------------------------------------------------------- fixtures

fn sampledRes(group: u32, binding: u32, sample_type: c.WGPUTextureSampleType) abi.WgzResource {
    return .{ .group = group, .binding = binding, .kind = .sampled_texture, .min_binding_size = 0, .sample_type = sample_type, .view_dimension = dim2d, .multisampled = 0, .storage_format = 0, .storage_access = 0 };
}

fn samplerRes(group: u32, binding: u32) abi.WgzResource {
    return ct.res(group, binding, .filtering_sampler, 0);
}

fn storageRes(group: u32, binding: u32, format: c.WGPUTextureFormat, access: c.WGPUStorageTextureAccess) abi.WgzResource {
    return .{ .group = group, .binding = binding, .kind = .storage_texture, .min_binding_size = 0, .sample_type = 0, .view_dimension = dim2d, .multisampled = 0, .storage_format = format, .storage_access = access };
}

fn withPairs(e: abi.WgzEntryPoint, pairs: []const abi.WgzSamplePair) abi.WgzEntryPoint {
    var out = e;
    out.pair_count = @intCast(pairs.len);
    out.pairs = pairs.ptr;
    return out;
}

const pair_0_1 = [_]abi.WgzSamplePair{.{ .texture_group = 0, .texture_binding = 0, .sampler_group = 0, .sampler_binding = 1 }};

fn texLayout(binding: u32, vis: u64, sample_type: c.WGPUTextureSampleType, multisampled: bool) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = vis, .texture = .{ .sampleType = sample_type, .viewDimension = dim2d, .multisampled = @intFromBool(multisampled) } };
}

fn smpLayout(binding: u32, vis: u64, kind: c.WGPUSamplerBindingType) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = vis, .sampler = .{ .type = kind } };
}

fn stoLayout(binding: u32, vis: u64, access: c.WGPUStorageTextureAccess, format: c.WGPUTextureFormat) c.WGPUBindGroupLayoutEntry {
    return .{ .binding = binding, .visibility = vis, .storageTexture = .{ .access = access, .format = format, .viewDimension = dim2d } };
}

fn viewEntry(binding: u32, view: c.WGPUTextureView) c.WGPUBindGroupEntry {
    return .{ .binding = binding, .textureView = view };
}

fn samplerEntry(binding: u32, s: c.WGPUSampler) c.WGPUBindGroupEntry {
    return .{ .binding = binding, .sampler = s };
}

fn samplerDesc() c.WGPUSamplerDescriptor {
    return .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };
}

fn samplerOf(rig: *Rig, d: c.WGPUSamplerDescriptor) c.WGPUSampler {
    return port.wgpuDeviceCreateSampler(rig.dev, &d);
}

fn viewOfDesc(tex: c.WGPUTexture, d: c.WGPUTextureViewDescriptor) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, &d);
}

/// A view of `count` mip levels from `base`, every other field defaulted.
fn mipView(tex: c.WGPUTexture, base: u32, count: u32) c.WGPUTextureView {
    return viewOfDesc(tex, .{ .format = c.WGPUTextureFormat_Undefined, .dimension = c.WGPUTextureViewDimension_Undefined, .baseMipLevel = base, .mipLevelCount = count, .baseArrayLayer = 0, .arrayLayerCount = tt.undefined_u32, .aspect = c.WGPUTextureAspect_All });
}

fn groupInfo(g: c.WGPUBindGroup) *bind_group_mod.BindGroup {
    return object.cast(bind_group_mod.BindGroup, g, "test");
}

fn expectGroupError(rig: *Rig, layout: c.WGPUBindGroupLayout, entries: []const c.WGPUBindGroupEntry, text: []const u8) !void {
    const before = rig.errorCount();
    const g = ct.groupOf(rig, layout, entries);
    defer port.wgpuBindGroupRelease(g);
    if (rig.errorCount() != before + 1 or std.mem.indexOf(u8, rig.lastError(), text) == null) {
        std.debug.print("wanted one error with \"{s}\", got {d} new, last \"{s}\"\n", .{ text, rig.errorCount() - before, rig.lastError() });
        return error.TestExpectedError;
    }
    try t.expectEqual(object.State.invalid, groupInfo(g).object.state());
}

fn moduleOf(rig: *Rig, entries: []const abi.WgzEntryPoint) c.WGPUShaderModule {
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, entries);
    return ct.module(rig, &src);
}

/// A compute pass over `groups` (bound in order from group 0) with `pipe`, finished and submitted; whether it submitted cleanly.
fn dispatchOnce(rig: *Rig, pipe: c.WGPUComputePipeline, groups: []const c.WGPUBindGroup) bool {
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, pipe);
    for (groups, 0..) |g, i| port.wgpuComputePassEncoderSetBindGroup(pass, @intCast(i), g, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    return tt.submit(rig, enc);
}

const storage_entries = [_]abi.WgzEntryPoint{ct.entry("main", compute, .{ 1, 1, 1 }, &[_]abi.WgzResource{storageRes(0, 0, r32f, c.WGPUStorageTextureAccess_WriteOnly)})};
const sample_entries = [_]abi.WgzEntryPoint{withPairs(ct.entry("main", compute, .{ 1, 1, 1 }, &[_]abi.WgzResource{ sampledRes(0, 0, c.WGPUTextureSampleType_Float), samplerRes(0, 1) }), &pair_0_1)};
const load_entries = [_]abi.WgzEntryPoint{ct.entry("main", compute, .{ 1, 1, 1 }, &[_]abi.WgzResource{sampledRes(0, 0, c.WGPUTextureSampleType_UnfilterableFloat)})};

// ---------------------------------------------------------------- descriptors

test "a sampled view and a sampler are written into the set, in the layout the texture samples in" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // An upload target samples in the read-only layout, a render target in GENERAL (see `texture.sampledLayout`).
    const uploaded = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const target = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.attachment);
    const v1 = tt.viewOf(uploaded);
    const v2 = tt.viewOf(target);
    const s = samplerOf(&rig, samplerDesc());
    const bgl = ct.bglOf(&rig, &.{ texLayout(0, compute, c.WGPUTextureSampleType_Float, false), smpLayout(1, compute, c.WGPUSamplerBindingType_Filtering) });
    const g1 = ct.groupOf(&rig, bgl, &.{ viewEntry(0, v1), samplerEntry(1, s) });
    const g2 = ct.groupOf(&rig, bgl, &.{ samplerEntry(1, s), viewEntry(0, v2) });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 2), fake.seen.image_descriptor_writes);

    const d1 = fake.descriptorImage(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 0).?;
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), d1.layout);
    try t.expectEqual(@as(vc.VkDescriptorType, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE), d1.descriptor_type);
    try t.expectEqual(@as(usize, 0), d1.image);
    const d2 = fake.descriptorImage(fake.setSlot(groupInfo(g2).hal.?.vulkan.set), 0).?;
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), d2.layout);
    try t.expectEqual(@as(usize, 1), d2.image);
    try t.expect(fake.descriptorSampler(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 1) != null);
    try t.expect(fake.descriptorSampler(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 0) == null);
    try t.expect(fake.descriptorSampler(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 7) == null); // a binding the layout does not have
    try t.expect(fake.descriptorImage(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 1) == null);
    try t.expect(fake.descriptorImage(fake.setSlot(groupInfo(g1).hal.?.vulkan.set), 7) == null);

    // The group keeps the view and the sampler alive after the app lets go.
    port.wgpuTextureViewRelease(v1);
    port.wgpuSamplerRelease(s);
    try t.expectEqual(@as(i32, 2), fake.seen.live_views);
    try t.expectEqual(@as(i32, 1), fake.seen.live_samplers);
    port.wgpuBindGroupRelease(g1);
    port.wgpuBindGroupRelease(g2);
    port.wgpuTextureViewRelease(v2);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuTextureRelease(uploaded);
    port.wgpuTextureRelease(target);
    try rig.deinit();
}

test "a storage view is a storage image descriptor in GENERAL" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, r32f, storage_usage | tt.copy_src);
    const v = tt.viewOf(tex);
    const bgl = ct.bglOf(&rig, &.{stoLayout(0, compute, c.WGPUStorageTextureAccess_WriteOnly, r32f)});
    const g = ct.groupOf(&rig, bgl, &.{viewEntry(0, v)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const d = fake.descriptorImage(fake.setSlot(groupInfo(g).hal.?.vulkan.set), 0).?;
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), d.layout);
    try t.expectEqual(@as(vc.VkDescriptorType, vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE), d.descriptor_type);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- bind group entries against the layout

test "bind group entries: a texture or sampler entry that does not fit its layout entry is an error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const upload = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const copy_only = tt.simple(&rig, 4, 4, rgba8, tt.copy_dst);
    const store = tt.simple(&rig, 4, 4, r32f, storage_usage | binding_usage);
    const store_rgba = tt.simple(&rig, 4, 4, rgba8, storage_usage);
    const upload_view = tt.viewOf(upload);
    const copy_view = tt.viewOf(copy_only);
    const store_view = tt.viewOf(store);
    const rgba_store_view = tt.viewOf(store_rgba);
    const smp = samplerOf(&rig, samplerDesc());
    const buf = rig.buffer(ct.uniform_usage, 256);

    const sampled = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, false)});
    const storage = ct.bglOf(&rig, &.{stoLayout(0, compute, c.WGPUStorageTextureAccess_WriteOnly, r32f)});
    const sampler = ct.bglOf(&rig, &.{smpLayout(0, compute, c.WGPUSamplerBindingType_Filtering)});

    // What Vulkan needs, whatever the build: the right resource kind and the usage the descriptor type is.
    try expectGroupError(&rig, sampled, &.{ct.bufEntry(0, buf, 0, ct.whole)}, "binding 0 is a texture binding but no texture view was given");
    try expectGroupError(&rig, sampler, &.{viewEntry(0, upload_view)}, "binding 0 is a sampler binding but no sampler was given");
    try expectGroupError(&rig, sampled, &.{viewEntry(0, copy_view)}, "the view's texture lacks the TEXTURE_BINDING usage");
    try expectGroupError(&rig, storage, &.{viewEntry(0, upload_view)}, "the view's texture lacks the STORAGE_BINDING usage");
    try expectGroupError(&rig, sampled, &.{.{ .binding = 0, .textureView = upload_view, .sampler = smp }}, "exactly one of buffer, sampler and textureView");

    // The WebGPU rules, in validating builds.
    if (errors.validation) {
        try expectGroupError(&rig, storage, &.{viewEntry(0, rgba_store_view)}, "the layout's storage format is");
        const dim_layout = ct.bglOf(&rig, &.{.{ .binding = 0, .visibility = compute, .texture = .{ .sampleType = c.WGPUTextureSampleType_Float, .viewDimension = c.WGPUTextureViewDimension_2DArray } }});
        try expectGroupError(&rig, dim_layout, &.{viewEntry(0, upload_view)}, "the layout wants a 2d-array view and the view is 2d");
        port.wgpuBindGroupLayoutRelease(dim_layout);
        const ms_layout = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, true)});
        try expectGroupError(&rig, ms_layout, &.{viewEntry(0, upload_view)}, "the layout is multisampled and the view's texture is single-sampled");
        port.wgpuBindGroupLayoutRelease(ms_layout);
        const sint = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Sint, false)});
        try expectGroupError(&rig, sint, &.{viewEntry(0, upload_view)}, "the layout wants sample type sint and the view's is float");
        port.wgpuBindGroupLayoutRelease(sint);
        // r32float is unfilterable until the device has float32-filterable.
        try expectGroupError(&rig, sampled, &.{viewEntry(0, store_view)}, "the layout wants sample type float and the view's is unfilterable-float");
        const comparison = ct.bglOf(&rig, &.{smpLayout(0, compute, c.WGPUSamplerBindingType_Comparison)});
        try expectGroupError(&rig, comparison, &.{samplerEntry(0, smp)}, "the layout's sampler is a comparison one and the sampler does not compare");
        port.wgpuBindGroupLayoutRelease(comparison);
        var linear = samplerDesc();
        linear.magFilter = c.WGPUFilterMode_Linear;
        const linear_sampler = samplerOf(&rig, linear);
        const non_filtering = ct.bglOf(&rig, &.{smpLayout(0, compute, c.WGPUSamplerBindingType_NonFiltering)});
        try expectGroupError(&rig, non_filtering, &.{samplerEntry(0, linear_sampler)}, "non-filtering and the sampler has a linear filter");
        port.wgpuBindGroupLayoutRelease(non_filtering);
        var comparing = samplerDesc();
        comparing.compare = c.WGPUCompareFunction_Less;
        const compare_sampler = samplerOf(&rig, comparing);
        try expectGroupError(&rig, sampler, &.{samplerEntry(0, compare_sampler)}, "the layout's sampler is not a comparison one and the sampler compares");
        port.wgpuSamplerRelease(linear_sampler);
        port.wgpuSamplerRelease(compare_sampler);
        // A view of several mip levels is no storage binding.
        const mips = tt.texture(&rig, blk: {
            var d = tt.desc2d(4, 4, r32f, storage_usage);
            d.mipLevelCount = 2;
            break :blk d;
        });
        const both = tt.viewOf(mips);
        try expectGroupError(&rig, storage, &.{viewEntry(0, both)}, "a storage view has one mip level, not 2");
        port.wgpuTextureViewRelease(both);
        port.wgpuTextureRelease(mips);
    }

    // What fits is accepted.
    const ok = ct.groupOf(&rig, sampled, &.{viewEntry(0, upload_view)});
    port.wgpuBindGroupRelease(ok);
    const ok_storage = ct.groupOf(&rig, storage, &.{viewEntry(0, store_view)});
    port.wgpuBindGroupRelease(ok_storage);
    const ok_sampler = ct.groupOf(&rig, sampler, &.{samplerEntry(0, smp)});
    port.wgpuBindGroupRelease(ok_sampler);

    port.wgpuBufferRelease(buf);
    for ([_]c.WGPUBindGroupLayout{ sampled, storage, sampler }) |l| port.wgpuBindGroupLayoutRelease(l);
    port.wgpuSamplerRelease(smp);
    for ([_]c.WGPUTextureView{ upload_view, copy_view, store_view, rgba_store_view }) |v| port.wgpuTextureViewRelease(v);
    for ([_]c.WGPUTexture{ upload, copy_only, store, store_rgba }) |x| port.wgpuTextureRelease(x);
    try rig.deinit();
}

test "a depth-stencil view is bound as one aspect, with the sample type of that aspect" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, binding_usage | tt.attachment);
    const both = tt.viewOf(tex);
    const depth_view = viewOfDesc(tex, .{ .format = c.WGPUTextureFormat_Undefined, .dimension = c.WGPUTextureViewDimension_Undefined, .baseMipLevel = 0, .mipLevelCount = 1, .baseArrayLayer = 0, .arrayLayerCount = 1, .aspect = c.WGPUTextureAspect_DepthOnly });
    const stencil_view = viewOfDesc(tex, .{ .format = c.WGPUTextureFormat_Undefined, .dimension = c.WGPUTextureViewDimension_Undefined, .baseMipLevel = 0, .mipLevelCount = 1, .baseArrayLayer = 0, .arrayLayerCount = 1, .aspect = c.WGPUTextureAspect_StencilOnly });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const depth = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Depth, false)});
    const unfilterable = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_UnfilterableFloat, false)});
    const uint = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Uint, false)});

    // Vulkan names one aspect in a descriptor's view, whatever the build checks.
    try expectGroupError(&rig, depth, &.{viewEntry(0, both)}, "a view of a depth-stencil format needs one aspect to be bound");
    // A depth aspect is a depth or an unfilterable-float texture, the stencil aspect a uint one.
    const g1 = ct.groupOf(&rig, depth, &.{viewEntry(0, depth_view)});
    const g2 = ct.groupOf(&rig, unfilterable, &.{viewEntry(0, depth_view)});
    const g3 = ct.groupOf(&rig, uint, &.{viewEntry(0, stencil_view)});
    try t.expectEqual(@as(object.State, .valid), groupInfo(g1).object.state());
    try t.expectEqual(@as(object.State, .valid), groupInfo(g2).object.state());
    try t.expectEqual(@as(object.State, .valid), groupInfo(g3).object.state());
    if (errors.validation) {
        try expectGroupError(&rig, uint, &.{viewEntry(0, depth_view)}, "the layout wants sample type uint and the view's is depth");
        try expectGroupError(&rig, depth, &.{viewEntry(0, stencil_view)}, "the layout wants sample type depth and the view's is uint");
    }
    for ([_]c.WGPUBindGroup{ g1, g2, g3 }) |g| port.wgpuBindGroupRelease(g);
    for ([_]c.WGPUBindGroupLayout{ depth, unfilterable, uint }) |l| port.wgpuBindGroupLayoutRelease(l);
    for ([_]c.WGPUTextureView{ both, depth_view, stencil_view }) |v| port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a multisampled texture is bound as a multisampled texture, and r32float is float with float32-filterable" {
    var rig: Rig = undefined;
    try rig.initWith(.{}, std.heap.page_allocator, true, &.{c.WGPUFeatureName_Float32Filterable});
    var d = tt.desc2d(4, 4, rgba8, binding_usage | tt.attachment);
    d.sampleCount = 4;
    const ms = tt.texture(&rig, d);
    const ms_view = tt.viewOf(ms);
    const ms_layout = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, true)});
    const g = ct.groupOf(&rig, ms_layout, &.{viewEntry(0, ms_view)});
    try t.expectEqual(@as(object.State, .valid), groupInfo(g).object.state());
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    if (errors.validation) {
        const single = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, false)});
        try expectGroupError(&rig, single, &.{viewEntry(0, ms_view)}, "the layout is single-sampled and the view's texture is multisampled");
        port.wgpuBindGroupLayoutRelease(single);
    }
    port.wgpuBindGroupRelease(g);

    // With the feature the device was created with, r32float views sample as float.
    const f32tex = tt.simple(&rig, 4, 4, r32f, binding_usage | tt.copy_dst);
    const f32view = tt.viewOf(f32tex);
    const float_layout = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, false)});
    const errors_before = rig.errorCount();
    const g2 = ct.groupOf(&rig, float_layout, &.{viewEntry(0, f32view)});
    try t.expectEqual(@as(object.State, .valid), groupInfo(g2).object.state());
    try t.expectEqual(errors_before, rig.errorCount());
    port.wgpuBindGroupRelease(g2);
    port.wgpuBindGroupLayoutRelease(float_layout);
    port.wgpuTextureViewRelease(f32view);
    port.wgpuTextureRelease(f32tex);
    port.wgpuBindGroupLayoutRelease(ms_layout);
    port.wgpuTextureViewRelease(ms_view);
    port.wgpuTextureRelease(ms);
    try rig.deinit();
}

test "a bind group on a destroyed texture is invalid, and a submit that uses a group whose texture was destroyed is refused" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const doomed = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const v = tt.viewOf(tex);
    const v_doomed = tt.viewOf(doomed);
    const bgl = ct.bglOf(&rig, &.{texLayout(0, compute, c.WGPUTextureSampleType_Float, false)});
    const g = ct.groupOf(&rig, bgl, &.{viewEntry(0, v_doomed)});
    port.wgpuTextureDestroy(doomed);
    try expectGroupError(&rig, bgl, &.{viewEntry(0, v_doomed)}, "the texture was destroyed");

    const mod = moduleOf(&rig, &load_entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const auto = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const fine = ct.groupOf(&rig, auto, &.{viewEntry(0, v)});
    // The group made before the destroy is refused at submit, with nothing run.
    try t.expect(dispatchOnce(&rig, pipe, &.{fine}));
    const dispatches = gpu.log.dispatches;
    const before = rig.errorCount();
    port.wgpuTextureDestroy(tex);
    try t.expect(!dispatchOnce(&rig, pipe, &.{fine}));
    try t.expectEqual(before + 1, rig.errorCount());
    try t.expect(std.mem.indexOf(u8, rig.lastError(), "a bind group binds a texture view, but the texture was destroyed") != null);
    try t.expectEqual(dispatches, gpu.log.dispatches);
    port.wgpuBindGroupRelease(fine);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(auto);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureViewRelease(v_doomed);
    port.wgpuTextureRelease(tex);
    port.wgpuTextureRelease(doomed);
    try rig.deinit();
}

// ---------------------------------------------------------------- compute

test "a dispatch zero-fills a storage texture nothing wrote, then leaves it in GENERAL" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, r32f, storage_usage | tt.copy_src);
    const v = tt.viewOf(tex);
    const mod = moduleOf(&rig, &storage_entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const g = ct.groupOf(&rig, bgl, &.{viewEntry(0, v)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // Fresh image memory is poisoned, so the zeros are the port's.
    try t.expectEqual(@as(u8, 0xAA), tt.pixels(0)[0]);

    try t.expect(dispatchOnce(&rig, pipe, &.{g}));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    for (tt.pixels(0)) |b| try t.expectEqual(@as(u8, 0), b);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(0));
    try t.expectEqual(@as(u32, 1), fake.seen.image_descriptor_reads);

    // The second dispatch finds it defined: no clear, and no transition either.
    const barriers = fake.seen.image_barriers;
    try t.expect(dispatchOnce(&rig, pipe, &.{g}));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    try t.expectEqual(barriers, fake.seen.image_barriers);
    try t.expectEqual(@as(u32, 2), gpu.log.dispatches);

    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a sampled texture that was written whole is read as written, in the read-only layout" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const pattern = tt.pattern(64);
    tt.writeTex(&rig, tt.copyTex(tex, 0, 0, 0, 0), &pattern, .{ .offset = 0, .bytesPerRow = 16, .rowsPerImage = 4 }, tt.extent(4, 4, 1));
    const v = tt.viewOf(tex);
    const s = samplerOf(&rig, samplerDesc());
    const mod = moduleOf(&rig, &sample_entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const g = ct.groupOf(&rig, bgl, &.{ viewEntry(0, v), samplerEntry(1, s) });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expect(dispatchOnce(&rig, pipe, &.{g}));
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    try t.expectEqualSlices(u8, &pattern, tt.pixels(0)[0..64]);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), fake.imageLayout(0));
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuSamplerRelease(s);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a texture a dispatch stores into is sampled by the next one after a barrier, in GENERAL" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.simple(&rig, 4, 4, r32f, storage_usage | binding_usage);
    const v = tt.viewOf(tex);
    const store_mod = moduleOf(&rig, &storage_entries);
    const load_mod = moduleOf(&rig, &load_entries);
    const store_pipe = ct.pipelineOf(&rig, store_mod, null, "main");
    const load_pipe = ct.pipelineOf(&rig, load_mod, null, "main");
    const store_bgl = port.wgpuComputePipelineGetBindGroupLayout(store_pipe, 0);
    const load_bgl = port.wgpuComputePipelineGetBindGroupLayout(load_pipe, 0);
    const store_group = ct.groupOf(&rig, store_bgl, &.{viewEntry(0, v)});
    const load_group = ct.groupOf(&rig, load_bgl, &.{viewEntry(0, v)});
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, store_pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, store_group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderSetPipeline(pass, load_pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, load_group, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(tt.submit(&rig, enc));

    // The texture samples in GENERAL because it can be stored into, so the one layout fits both descriptors.
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(0));
    try t.expectEqual(@as(u32, 2), gpu.log.dispatches);
    const log = gpu.log.dispatch_log[1];
    try t.expect(log.barrier);
    try t.expect(log.src_access & vc.VK_ACCESS_2_SHADER_STORAGE_WRITE_BIT != 0);
    // (the Vulkan 1.1 path's shader read is any shader read)
    const storage_read: u64 = if (rig.device.hal.vulkan.fallback) vc.VK_ACCESS_2_SHADER_STORAGE_READ_BIT else 0;
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_SHADER_SAMPLED_READ_BIT) | storage_read, log.dst_access);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_COMPUTE_SHADER_BIT), log.dst_stage);

    port.wgpuBindGroupRelease(store_group);
    port.wgpuBindGroupRelease(load_group);
    port.wgpuBindGroupLayoutRelease(store_bgl);
    port.wgpuBindGroupLayoutRelease(load_bgl);
    port.wgpuComputePipelineRelease(store_pipe);
    port.wgpuComputePipelineRelease(load_pipe);
    port.wgpuShaderModuleRelease(store_mod);
    port.wgpuShaderModuleRelease(load_mod);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

const mixed_resources = [_]abi.WgzResource{
    storageRes(0, 0, r32f, c.WGPUStorageTextureAccess_WriteOnly),
    sampledRes(0, 1, c.WGPUTextureSampleType_UnfilterableFloat),
};
const mixed_entries = [_]abi.WgzEntryPoint{ct.entry("main", compute, .{ 1, 1, 1 }, &mixed_resources)};

test "one dispatch may store into one mip level and sample another, and not the same one" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.texture(&rig, blk: {
        var d = tt.desc2d(4, 4, r32f, storage_usage | binding_usage);
        d.mipLevelCount = 2;
        break :blk d;
    });
    const mip0 = mipView(tex, 0, 1);
    const mip1 = mipView(tex, 1, 1);
    const mod = moduleOf(&rig, &mixed_entries);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const bgl = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    const apart = ct.groupOf(&rig, bgl, &.{ viewEntry(0, mip0), viewEntry(1, mip1) });
    const overlapping = ct.groupOf(&rig, bgl, &.{ viewEntry(0, mip0), viewEntry(1, mip0) });
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    try t.expect(dispatchOnce(&rig, pipe, &.{apart}));
    // Both mips were zero-filled (a clear for each) and the one layout serves both descriptors.
    try t.expectEqual(@as(u32, 2), gpu.log.clears);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(0));
    if (errors.validation) {
        const enc = rig.encoder();
        const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
        port.wgpuComputePassEncoderSetPipeline(pass, pipe);
        port.wgpuComputePassEncoderSetBindGroup(pass, 0, overlapping, 0, null);
        port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
        port.wgpuComputePassEncoderEnd(pass);
        port.wgpuComputePassEncoderRelease(pass);
        const got = rt.finishError(&rig, enc);
        try t.expect(std.mem.indexOf(u8, got, "binding 0 of group 0 writes a texture subresource that binding 1 of group 0 also binds") != null);
    }

    port.wgpuBindGroupRelease(apart);
    port.wgpuBindGroupRelease(overlapping);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuTextureViewRelease(mip0);
    port.wgpuTextureViewRelease(mip1);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- render

const position_in = [_]abi.WgzIo{rt.io(0, .f32, 2, .perspective)};
const varying = [_]abi.WgzIo{rt.io(0, .f32, 4, .perspective)};
const draw_resources = [_]abi.WgzResource{ sampledRes(0, 0, c.WGPUTextureSampleType_Float), samplerRes(0, 1) };
const draw_entries = [_]abi.WgzEntryPoint{
    rt.stage("vs", rt.vertex_stage, &.{}, &position_in, &varying),
    withPairs(rt.stage("fs", rt.fragment_stage, &draw_resources, &varying, &varying), &pair_0_1),
};

/// A draw of a triangle sampling `group` into `target`, finished and, when `submit`, submitted; the error that reported, or "".
fn drawOnce(rig: *Rig, submit: bool, pipe: c.WGPURenderPipeline, group: c.WGPUBindGroup, target: c.WGPUTextureView, vertices: c.WGPUBuffer) []const u8 {
    const enc = rig.encoder();
    const att: c.WGPURenderPassColorAttachment = .{ .view = target, .depthSlice = tt.undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const pd: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &pd);
    port.wgpuRenderPassEncoderSetPipeline(pass, pipe);
    port.wgpuRenderPassEncoderSetBindGroup(pass, 0, group, 0, null);
    port.wgpuRenderPassEncoderSetVertexBuffer(pass, 0, vertices, 0, ct.whole);
    port.wgpuRenderPassEncoderDraw(pass, 3, 1, 0, 0);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    if (!submit) return rt.finishError(rig, enc);
    const before = rig.errorCount();
    return if (tt.submit(rig, enc) and rig.errorCount() == before) "" else rig.lastError();
}

test "a draw samples a texture nothing wrote as zeros, in the read-only layout, after a barrier before the pass" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const source = tt.simple(&rig, 4, 4, rgba8, binding_usage | tt.copy_dst);
    const target = tt.simple(&rig, 4, 4, rgba8, tt.attachment | tt.copy_src);
    const sv = tt.viewOf(source);
    const tv = tt.viewOf(target);
    const s = samplerOf(&rig, samplerDesc());
    const mod = rt.moduleOf(&rig, &draw_entries);
    var d: rt.Desc = undefined;
    d.init(mod, null);
    const pipe = rt.pipelineOf(&rig, &d);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
    const g = ct.groupOf(&rig, bgl, &.{ viewEntry(0, sv), samplerEntry(1, s) });
    const vertices = rig.buffer(c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_CopyDst, 64);
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    try t.expectEqualStrings("", drawOnce(&rig, true, pipe, g, tv, vertices));
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    try t.expectEqual(@as(u32, 1), gpu.log.clears); // the source's zero-fill, before the pass
    for (tt.pixels(0)) |b| try t.expectEqual(@as(u8, 0), b);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), fake.imageLayout(0));
    try t.expectEqual(@as(u32, 1), fake.seen.image_descriptor_reads);

    port.wgpuBufferRelease(vertices);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuSamplerRelease(s);
    port.wgpuTextureViewRelease(sv);
    port.wgpuTextureViewRelease(tv);
    port.wgpuTextureRelease(source);
    port.wgpuTextureRelease(target);
    try rig.deinit();
}

test "a pass may render into one mip level of a texture and sample another, and not the same one" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = tt.texture(&rig, blk: {
        var d = tt.desc2d(4, 4, rgba8, binding_usage | tt.attachment);
        d.mipLevelCount = 2;
        break :blk d;
    });
    const mip0 = mipView(tex, 0, 1);
    const mip1 = mipView(tex, 1, 1);
    const s = samplerOf(&rig, samplerDesc());
    const mod = rt.moduleOf(&rig, &draw_entries);
    var d: rt.Desc = undefined;
    d.init(mod, null);
    const pipe = rt.pipelineOf(&rig, &d);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
    const g = ct.groupOf(&rig, bgl, &.{ viewEntry(0, mip0), samplerEntry(1, s) });
    const vertices = rig.buffer(c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_CopyDst, 64);
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    // Mip 1 is rendered into while mip 0 is sampled: the one layout of the scope is GENERAL, which is what the descriptor says.
    try t.expectEqualStrings("", drawOnce(&rig, true, pipe, g, mip1, vertices));
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(0));

    if (errors.validation) {
        const got = drawOnce(&rig, false, pipe, g, mip0, vertices);
        try t.expect(std.mem.indexOf(u8, got, "binding 0 of group 0 binds a texture subresource that is also a color attachment of the pass") != null);
    }

    port.wgpuBufferRelease(vertices);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    port.wgpuSamplerRelease(s);
    port.wgpuTextureViewRelease(mip0);
    port.wgpuTextureViewRelease(mip1);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- the sample pair check

test "a pipeline with an explicit layout may not sample an unfilterable-float texture with a filtering sampler" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const render_mod = rt.moduleOf(&rig, &draw_entries);
    const compute_mod = moduleOf(&rig, &sample_entries);
    const text = "the shader samples the unfilterable-float texture at binding 0 of group 0 with the filtering sampler at binding 1 of group 0";

    const layouts = [_]struct { texture: c.WGPUTextureSampleType, sampler: c.WGPUSamplerBindingType, fails: bool }{
        .{ .texture = c.WGPUTextureSampleType_UnfilterableFloat, .sampler = c.WGPUSamplerBindingType_Filtering, .fails = true },
        .{ .texture = c.WGPUTextureSampleType_UnfilterableFloat, .sampler = c.WGPUSamplerBindingType_NonFiltering, .fails = false },
        .{ .texture = c.WGPUTextureSampleType_Float, .sampler = c.WGPUSamplerBindingType_Filtering, .fails = false },
    };
    for (layouts) |case| {
        const bgl = ct.bglOf(&rig, &.{ texLayout(0, compute | fragment, case.texture, false), smpLayout(1, compute | fragment, case.sampler) });
        const pl = ct.plOf(&rig, &.{bgl});
        var d: rt.Desc = undefined;
        d.init(render_mod, pl);
        const before = rig.errorCount();
        const render_pipe = rt.pipelineOf(&rig, &d);
        const compute_pipe = ct.pipelineOf(&rig, compute_mod, pl, "main");
        const compute_state = object.cast(@import("../pipeline.zig").ComputePipeline, compute_pipe, "test").object.state();
        const render_state = object.cast(@import("../render_pipeline.zig").RenderPipeline, render_pipe, "test").object.state();
        if (case.fails and errors.validation) {
            try t.expectEqual(before + 2, rig.errorCount());
            try t.expect(std.mem.indexOf(u8, rig.lastError(), text) != null);
            try t.expectEqual(object.State.invalid, compute_state);
            try t.expectEqual(object.State.invalid, render_state);
        } else {
            try t.expectEqual(before, rig.errorCount());
            try t.expectEqual(object.State.valid, compute_state);
            try t.expectEqual(object.State.valid, render_state);
        }
        port.wgpuRenderPipelineRelease(render_pipe);
        port.wgpuComputePipelineRelease(compute_pipe);
        port.wgpuPipelineLayoutRelease(pl);
        port.wgpuBindGroupLayoutRelease(bgl);
    }

    // An auto layout is derived from the shader, which says `float` for what it samples: never a conflict.
    const auto = ct.pipelineOf(&rig, compute_mod, null, "main");
    try t.expectEqual(object.State.valid, object.cast(@import("../pipeline.zig").ComputePipeline, auto, "test").object.state());
    port.wgpuComputePipelineRelease(auto);
    port.wgpuShaderModuleRelease(render_mod);
    port.wgpuShaderModuleRelease(compute_mod);
    try rig.deinit();
}

// ---------------------------------------------------------------- limits

test "a pass and a dispatch bind at most as many different textures as the port gathers barriers for" {
    const limit = bind_group_mod.max_bound_textures;
    var textures: [limit + 1]@import("../texture.zig").Texture = undefined;
    var views: [limit + 1]@import("../texture.zig").TextureView = undefined;
    var bound: [limit + 1]bind_group_mod.Bound = undefined;
    for (&bound, &views, &textures, 0..) |*b, *v, *tex, i| {
        v.texture = tex;
        b.* = .{ .binding = @intCast(i), .res = .{ .texture = .{ .view = v, .storage = false, .vertex = null, .fragment = .sampled_fragment, .compute = null } } };
    }
    var all: bind_group_mod.BindGroup = undefined;
    all.bound = bound[0..limit];
    var one_more: bind_group_mod.BindGroup = undefined;
    one_more.bound = bound[limit..];
    var again: bind_group_mod.BindGroup = undefined;
    again.bound = bound[0..3];

    var pass: @import("../encoder.zig").RenderPassEncoder = undefined;
    pass.bound_texture_count = 0;
    try t.expect(pass.noteTextures(&all) == null);
    try t.expect(pass.noteTextures(&again) == null); // a texture already in the set is not a new one
    try t.expectEqual(@as(usize, limit), pass.bound_texture_count);
    try t.expectEqualStrings("the pass binds more than 256 different textures, which is as many as the port tracks", pass.noteTextures(&one_more).?.text());

    // One draw or dispatch is checked the same way, over the groups of its pipeline layout.
    try t.expectEqual(@as(usize, limit), bind_group_mod.textureCount(&.{&all}));
    try t.expectEqual(@as(usize, limit + 1), bind_group_mod.textureCount(&.{ &all, &one_more }));
}

const ms_depth_resources = [_]abi.WgzResource{
    .{ .group = 0, .binding = 0, .kind = .sampled_texture, .min_binding_size = 0, .sample_type = c.WGPUTextureSampleType_Float, .view_dimension = dim2d, .multisampled = 1, .storage_format = 0, .storage_access = 0 },
    sampledRes(0, 1, c.WGPUTextureSampleType_Depth),
};
const ms_depth_entries = [_]abi.WgzEntryPoint{
    rt.stage("vs", rt.vertex_stage, &.{}, &position_in, &varying),
    rt.stage("fs", rt.fragment_stage, &ms_depth_resources, &varying, &varying),
};

test "a draw that samples a multisampled texture and a depth aspect zero-fills them with clears, and binds them in GENERAL" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, binding_usage | tt.attachment);
    d.sampleCount = 4;
    const ms = tt.texture(&rig, d);
    const depth = tt.simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, binding_usage | tt.attachment);
    const target = tt.simple(&rig, 4, 4, rgba8, tt.attachment);
    const ms_view = tt.viewOf(ms);
    const depth_view = viewOfDesc(depth, .{ .format = c.WGPUTextureFormat_Undefined, .dimension = c.WGPUTextureViewDimension_Undefined, .baseMipLevel = 0, .mipLevelCount = 1, .baseArrayLayer = 0, .arrayLayerCount = 1, .aspect = c.WGPUTextureAspect_DepthOnly });
    const target_view = tt.viewOf(target);
    const mod = rt.moduleOf(&rig, &ms_depth_entries);
    var desc: rt.Desc = undefined;
    desc.init(mod, null);
    const pipe = rt.pipelineOf(&rig, &desc);
    const bgl = port.wgpuRenderPipelineGetBindGroupLayout(pipe, 0);
    const g = ct.groupOf(&rig, bgl, &.{ viewEntry(0, ms_view), viewEntry(1, depth_view) });
    const vertices = rig.buffer(c.WGPUBufferUsage_Vertex | c.WGPUBufferUsage_CopyDst, 64);
    try t.expectEqual(@as(usize, 0), rig.errorCount());

    try t.expectEqualStrings("", drawOnce(&rig, true, pipe, g, target_view, vertices));
    try t.expectEqual(@as(u32, 1), gpu.log.draws);
    try t.expectEqual(@as(u32, 2), gpu.log.clears); // the multisampled color and the depth aspect
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(0));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.imageLayout(1));
    try t.expectEqual(@as(u32, 2), fake.seen.image_descriptor_reads);
    const depth_descriptor = fake.descriptorImage(fake.setSlot(groupInfo(g).hal.?.vulkan.set), 1).?;
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), depth_descriptor.layout);

    port.wgpuBufferRelease(vertices);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(bgl);
    port.wgpuRenderPipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    for ([_]c.WGPUTextureView{ ms_view, depth_view, target_view }) |v| port.wgpuTextureViewRelease(v);
    for ([_]c.WGPUTexture{ ms, depth, target }) |x| port.wgpuTextureRelease(x);
    try rig.deinit();
}

test "a texture bound in a pass conflicts with a depth-stencil attachment only through an aspect the pass writes or the binding writes" {
    const encoder_mod = @import("../encoder.zig");
    const texture_mod = @import("../texture.zig");
    const layout_mod = @import("../layout.zig");
    var tex: texture_mod.Texture = undefined;
    var other: texture_mod.Texture = undefined;
    var view: texture_mod.TextureView = undefined;
    view.texture = &tex;
    view.info = .{ .format = c.WGPUTextureFormat_Depth24PlusStencil8, .dimension = c.WGPUTextureViewDimension_2D, .base_mip = 0, .mip_count = 1, .base_layer = 0, .layer_count = 1, .aspect = .all, .usage = 0 };
    var apart: texture_mod.TextureView = view;
    apart.texture = &other;
    var depth: encoder_mod.DepthAttachment = .{
        .view = &view,
        .has_depth = true,
        .has_stencil = true,
        .depth_clear = false,
        .depth_clear_value = 0,
        .depth_discard = false,
        .depth_read_only = true,
        .stencil_clear = false,
        .stencil_clear_value = 0,
        .stencil_discard = false,
        .stencil_read_only = true,
    };

    var bgl: layout_mod.BindGroupLayout = undefined;
    var pl: layout_mod.PipelineLayout = undefined;
    pl.groups = &[_]*layout_mod.BindGroupLayout{&bgl};
    var bound = [_]bind_group_mod.Bound{.{ .binding = 3, .res = .{ .texture = .{ .view = &view, .storage = false, .vertex = null, .fragment = .sampled_fragment, .compute = null } } }};
    var group: bind_group_mod.BindGroup = undefined;
    group.bound = &bound;
    var groups: [layout_mod.max_groups]?*bind_group_mod.BindGroup = @splat(null);
    const no_colors: []const encoder_mod.ColorAttachment = &.{};
    const conflict = "binding 3 of group 0 binds a texture subresource that the pass's depth-stencil attachment uses in a way that conflicts";

    // nothing set in the group: nothing to conflict with
    try t.expect(encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth) == null);
    groups[0] = &group;
    // both aspects read-only and the binding reads: bound and attached at once, as the spec allows
    try t.expect(encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth) == null);
    // a writable depth aspect
    depth.depth_read_only = false;
    try t.expectEqualStrings(conflict, encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth).?.text());
    // a writable stencil aspect, the depth one read-only
    depth.depth_read_only = true;
    depth.stencil_read_only = false;
    try t.expectEqualStrings(conflict, encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth).?.text());
    // a writable aspect the format does not have is no conflict
    depth.has_stencil = false;
    try t.expect(encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth) == null);
    // read-only attachment, but the binding writes
    depth.has_stencil = true;
    depth.stencil_read_only = true;
    bound[0].res.texture.fragment = .storage_write_fragment;
    try t.expectEqualStrings(conflict, encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth).?.text());
    // a subresource apart from the attachment's
    var mip1 = view;
    mip1.info.base_mip = 1;
    bound[0].res.texture.view = &mip1;
    try t.expect(encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth) == null);
    // another texture
    bound[0].res.texture.view = &apart;
    try t.expect(encoder_mod.attachmentConflict(&pl, &groups, no_colors, depth) == null);
}
