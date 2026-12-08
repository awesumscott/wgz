//! Binding arrays (native-features.md, N8) through the exported `wgpu*` functions against `fake_vk.zig`: a layout entry's
//! `bindingArraySize`, the feature it needs, a group binding some of its elements by their bindings, the null descriptors and
//! sampler the others get, the shader's count against the layout's, and a dispatch reading each bound element in the layout its
//! texture is in (the fake checks every element as it checks a single view, and fails the rig's teardown on a violation).
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const adapter_mod = @import("../adapter.zig");
const fake = @import("fake_vk.zig");
const vk_adapter = @import("adapter.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("../buffer_tests.zig");
const tt = @import("../texture_tests.zig");
const ct = @import("../compute_tests.zig");
const bind_group_mod = @import("../bind_group.zig");
const layout_mod = @import("../layout.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const compute = ct.compute;

const binding_arrays = [_]c.WGPUFeatureName{@backingInt(adapter_mod.Feature.binding_arrays)};

/// A rig whose device has `binding_arrays`, on the Vulkan 1.3 path whatever `WGZ_VK_FORCE_1_1` says: a device on the 1.1 path has
/// no Vulkan 1.2 feature, so no binding arrays.
fn rigWith(rig: *Rig) !void {
    const vk_device = @import("device.zig");
    vk_device.force_fallback = false;
    defer vk_device.force_fallback = null;
    try rig.initWith(.{}, std.heap.page_allocator, true, &binding_arrays);
}

/// `count` sampled textures from binding 0, and `samplers` samplers after them.
fn arrayLayout(rig: *Rig, count: u32, samplers: u32) c.WGPUBindGroupLayout {
    const entries = [_]c.WGPUBindGroupLayoutEntry{
        .{ .binding = 0, .visibility = compute, .bindingArraySize = count, .texture = .{ .sampleType = c.WGPUTextureSampleType_Float, .viewDimension = c.WGPUTextureViewDimension_2D } },
        .{ .binding = count, .visibility = compute, .bindingArraySize = samplers, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } },
    };
    return ct.bglOf(rig, &entries);
}

fn setOf(g: c.WGPUBindGroup) usize {
    return fake.setSlot(object.cast(bind_group_mod.BindGroup, g, "test").hal.?.vulkan.set);
}

/// A group of `entries` on `l` is invalid, with one error saying `text`.
fn expectGroupError(rig: *Rig, l: c.WGPUBindGroupLayout, entries: []const c.WGPUBindGroupEntry, text: []const u8) !void {
    const before = rig.errorCount();
    const g = ct.groupOf(rig, l, entries);
    defer port.wgpuBindGroupRelease(g);
    try t.expectEqual(before + 1, rig.errorCount());
    try expectLastError(rig, text);
}

fn expectLastError(rig: *const Rig, text: []const u8) !void {
    if (std.mem.indexOf(u8, rig.lastError(), text) == null) {
        std.debug.print("wanted an error with \"{s}\", the last is \"{s}\"\n", .{ text, rig.lastError() });
        return error.TestExpectedError;
    }
}

test "a binding array needs the feature, which enables non-uniform indexing and null descriptors on the device" {
    var rig: Rig = undefined;
    try rig.init(.{});
    try t.expect(!fake.seen.null_descriptor_enabled and !fake.seen.non_uniform_indexing_enabled);
    const l = arrayLayout(&rig, 4, 1);
    try expectLastError(&rig, "binding 0 is a binding array, which needs the feature binding_arrays, which the device was not created with");
    port.wgpuBindGroupLayoutRelease(l);
    try rig.deinit();

    try rigWith(&rig);
    try t.expect(fake.seen.null_descriptor_enabled and fake.seen.non_uniform_indexing_enabled);
    try t.expect(port.wgpuDeviceHasFeature(rig.dev, binding_arrays[0]) != 0);
    try rig.deinit();
}

test "an adapter whose device takes the Vulkan 1.1 path has no binding arrays" {
    const vk_device = @import("device.zig");
    for ([_]bool{ true, false }) |fallback| {
        vk_device.force_fallback = fallback;
        defer vk_device.force_fallback = null;
        var rig: Rig = undefined;
        try rig.init(.{});
        try t.expectEqual(!fallback, port.wgpuAdapterHasFeature(rig.adapter, binding_arrays[0]) != 0);
        try rig.deinit();
    }
}

test "an adapter without null descriptors or non-uniform indexing has no binding arrays" {
    var desc: vk_adapter.Description = .{};
    try t.expect(vk_adapter.featuresFor(&desc).contains(.binding_arrays));
    desc.features.null_descriptor = false;
    try t.expect(!vk_adapter.featuresFor(&desc).contains(.binding_arrays));
    desc.features.null_descriptor = true;
    desc.features.sampled_image_array_non_uniform_indexing = false;
    try t.expect(!vk_adapter.featuresFor(&desc).contains(.binding_arrays));
}

test "a group binds a binding array's elements by their bindings, and the elements it leaves out read zero" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const a = tt.simple(&rig, 4, 4, tt.rgba8, tt.binding | tt.copy_dst);
    const b = tt.simple(&rig, 4, 4, tt.rgba8, tt.binding | tt.attachment);
    const va = tt.viewOf(a);
    const vb = tt.viewOf(b);
    const s = port.wgpuDeviceCreateSampler(rig.dev, &.{ .lodMaxClamp = 32, .maxAnisotropy = 1 });
    const l = arrayLayout(&rig, 4, 2);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const g = ct.groupOf(&rig, l, &.{ .{ .binding = 2, .textureView = vb }, .{ .binding = 0, .textureView = va }, .{ .binding = 5, .sampler = s } });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const set = setOf(g);
    // Each element in the layout its texture samples in; the unbound ones null, and the unbound sampler the device's.
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), fake.descriptorAt(set, 0, 0).?.image.layout);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), fake.descriptorAt(set, 0, 2).?.image.layout);
    try t.expect(fake.descriptorAt(set, 0, 1).? == .null_image and fake.descriptorAt(set, 0, 3).? == .null_image);
    try t.expectEqual(@as(u32, 2), fake.seen.null_descriptor_writes);
    try t.expect(fake.descriptorAt(set, 4, 1).? == .sampler);
    try t.expect(fake.descriptorAt(set, 4, 0).?.sampler.slot != fake.descriptorAt(set, 4, 1).?.sampler.slot);
    try t.expect(fake.descriptorAt(set, 4, 2) == null);
    // A second group shares the device's sampler.
    const g2 = ct.groupOf(&rig, l, &.{});
    try t.expectEqual(fake.descriptorAt(set, 4, 0).?.sampler.slot, fake.descriptorAt(setOf(g2), 4, 1).?.sampler.slot);
    try t.expectEqual(@as(i32, 2), fake.seen.live_samplers);

    // A binding past the array, an element given twice, an entry that does not fit its element.
    try expectGroupError(&rig, l, &.{.{ .binding = 6, .sampler = s }}, "entry 0 names binding 6, which the layout does not have");
    try expectGroupError(&rig, l, &.{ .{ .binding = 1, .textureView = va }, .{ .binding = 1, .textureView = vb } }, "binding 1 is given twice");
    try expectGroupError(&rig, l, &.{.{ .binding = 4, .textureView = va }}, "binding 4 is a sampler binding but no sampler was given");

    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupRelease(g2);
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuSamplerRelease(s);
    port.wgpuTextureViewRelease(va);
    port.wgpuTextureViewRelease(vb);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    try rig.deinit();
}

test "every entry of a layout with a binding array that is not an array needs an entry" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const buf = rig.buffer(ct.uniform_usage, 16);
    const entries = [_]c.WGPUBindGroupLayoutEntry{
        .{ .binding = 0, .visibility = compute, .bindingArraySize = 2, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } },
        ct.bglEntry(2, compute, c.WGPUBufferBindingType_Uniform),
    };
    const l = ct.bglOf(&rig, &entries);
    try expectGroupError(&rig, l, &.{}, "binding 2 of the layout is given no entry");
    const before = rig.errorCount();
    const g = ct.groupOf(&rig, l, &.{ct.bufEntry(2, buf, 0, 16)});
    try t.expectEqual(before, rig.errorCount());
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuBufferRelease(buf);
    try rig.deinit();
}

fn arrayRes(count: u32) [2]abi.WgzResource {
    var tex: abi.WgzResource = .{ .group = 0, .binding = 0, .kind = .sampled_texture, .min_binding_size = 0, .sample_type = c.WGPUTextureSampleType_UnfilterableFloat, .view_dimension = c.WGPUTextureViewDimension_2D, .multisampled = 0, .storage_format = 0, .storage_access = 0, .count = count };
    _ = &tex;
    var smp = ct.res(0, count, .filtering_sampler, 0);
    smp.count = 2;
    return .{ tex, smp };
}

test "a pipeline's binding array has the layout's count, kept in every build, and an auto layout takes the shader's" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const four = arrayRes(4);
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", compute, .{ 1, 1, 1 }, &four)};
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &entries);
    const mod = ct.module(&rig, &src);
    const narrow = arrayLayout(&rig, 2, 2);
    const pl = ct.plOf(&rig, &.{narrow});
    const before = rig.errorCount();
    const bad = ct.pipelineOf(&rig, mod, pl, "main");
    try t.expectEqual(before + 1, rig.errorCount());
    try expectLastError(&rig, "binding 0 of group 0 has 4 elements in the shader and 2 in the bind group layout");
    port.wgpuComputePipelineRelease(bad);

    const auto = ct.pipelineOf(&rig, mod, null, "main");
    try t.expectEqual(before + 1, rig.errorCount());
    const derived = port.wgpuComputePipelineGetBindGroupLayout(auto, 0);
    const got = object.cast(layout_mod.BindGroupLayout, derived, "test").entries;
    try t.expectEqual(@as(u32, 4), got[0].count);
    try t.expectEqual(@as(u32, 2), got[1].count);
    port.wgpuBindGroupLayoutRelease(derived);
    port.wgpuComputePipelineRelease(auto);
    port.wgpuPipelineLayoutRelease(pl);
    port.wgpuBindGroupLayoutRelease(narrow);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}

test "a dispatch reads each bound element in its texture's layout, after the texture is zeroed, and an unbound one not at all" {
    var rig: Rig = undefined;
    try rigWith(&rig);
    const four = arrayRes(4);
    const entries = [_]abi.WgzEntryPoint{ct.entry("main", compute, .{ 1, 1, 1 }, &four)};
    var src: ct.Source = undefined;
    src.init(&ct.plain_words, &entries);
    const mod = ct.module(&rig, &src);
    const pipe = ct.pipelineOf(&rig, mod, null, "main");
    const l = port.wgpuComputePipelineGetBindGroupLayout(pipe, 0);
    // Two textures never written: the dispatch's scope zeroes them before the shader reads them.
    const a = tt.simple(&rig, 4, 4, tt.rgba8, tt.binding);
    const b = tt.simple(&rig, 4, 4, tt.rgba8, tt.binding);
    const va = tt.viewOf(a);
    const vb = tt.viewOf(b);
    const s = port.wgpuDeviceCreateSampler(rig.dev, &.{ .lodMaxClamp = 32, .maxAnisotropy = 1 });
    const g = ct.groupOf(&rig, l, &.{ .{ .binding = 1, .textureView = va }, .{ .binding = 3, .textureView = vb }, .{ .binding = 4, .sampler = s } });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    const reads = fake.seen.image_descriptor_reads;
    const clears = gpu.log.clears;
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginComputePass(enc, null);
    port.wgpuComputePassEncoderSetPipeline(pass, pipe);
    port.wgpuComputePassEncoderSetBindGroup(pass, 0, g, 0, null);
    port.wgpuComputePassEncoderDispatchWorkgroups(pass, 1, 1, 1);
    port.wgpuComputePassEncoderEnd(pass);
    port.wgpuComputePassEncoderRelease(pass);
    try t.expect(tt.submit(&rig, enc));
    try t.expectEqual(reads + 2, fake.seen.image_descriptor_reads);
    try t.expectEqual(clears + 2, gpu.log.clears);
    port.wgpuBindGroupRelease(g);
    port.wgpuBindGroupLayoutRelease(l);
    port.wgpuSamplerRelease(s);
    port.wgpuTextureViewRelease(va);
    port.wgpuTextureViewRelease(vb);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    port.wgpuComputePipelineRelease(pipe);
    port.wgpuShaderModuleRelease(mod);
    try rig.deinit();
}
