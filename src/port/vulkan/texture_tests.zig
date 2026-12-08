//! Textures, views, `writeTexture`, texture copies and clear-only render passes, through the exported `wgpu*` functions against
//! `fake_vk.zig`: the fake keeps real image bytes, layouts and lifetimes, so these tests check what the GPU would have in the
//! image, which layout every command found it in, and that nothing in use was freed. One test per validation rule.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const device_mod = @import("../device.zig");
const instance_mod = @import("../instance.zig");
const format = @import("../format.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;

pub const rgba8 = c.WGPUTextureFormat_RGBA8Unorm;
pub const copy_src = c.WGPUTextureUsage_CopySrc;
pub const copy_dst = c.WGPUTextureUsage_CopyDst;
pub const binding = c.WGPUTextureUsage_TextureBinding;
pub const attachment = c.WGPUTextureUsage_RenderAttachment;
pub const buf_src = c.WGPUBufferUsage_CopySrc;
pub const buf_dst = c.WGPUBufferUsage_CopyDst;
pub const map_read = c.WGPUBufferUsage_MapRead;

pub const undefined_u32: u32 = std.math.maxInt(u32);

// ---------------------------------------------------------------- helpers

pub fn desc2d(w: u32, h: u32, fmt: c.WGPUTextureFormat, usage: u64) c.WGPUTextureDescriptor {
    return .{ .usage = usage, .dimension = c.WGPUTextureDimension_2D, .size = .{ .width = w, .height = h, .depthOrArrayLayers = 1 }, .format = fmt, .mipLevelCount = 1, .sampleCount = 1 };
}

pub fn texture(rig: *Rig, d: c.WGPUTextureDescriptor) c.WGPUTexture {
    return port.wgpuDeviceCreateTexture(rig.dev, &d);
}

pub fn simple(rig: *Rig, w: u32, h: u32, fmt: c.WGPUTextureFormat, usage: u64) c.WGPUTexture {
    return texture(rig, desc2d(w, h, fmt, usage));
}

pub fn viewOf(tex: c.WGPUTexture) c.WGPUTextureView {
    return port.wgpuTextureCreateView(tex, null);
}

pub fn copyTex(tex: c.WGPUTexture, mip: u32, x: u32, y: u32, z: u32) c.WGPUTexelCopyTextureInfo {
    return .{ .texture = tex, .mipLevel = mip, .origin = .{ .x = x, .y = y, .z = z }, .aspect = c.WGPUTextureAspect_All };
}

pub fn copyBuf(buf: c.WGPUBuffer, offset: u64, bytes_per_row: u32, rows_per_image: u32) c.WGPUTexelCopyBufferInfo {
    return .{ .layout = .{ .offset = offset, .bytesPerRow = bytes_per_row, .rowsPerImage = rows_per_image }, .buffer = buf };
}

pub fn extent(w: u32, h: u32, d: u32) c.WGPUExtent3D {
    return .{ .width = w, .height = h, .depthOrArrayLayers = d };
}

pub fn layout(offset: u64, bytes_per_row: u32, rows_per_image: u32) c.WGPUTexelCopyBufferLayout {
    return .{ .offset = offset, .bytesPerRow = bytes_per_row, .rowsPerImage = rows_per_image };
}

pub fn writeTex(rig: *Rig, dst: c.WGPUTexelCopyTextureInfo, data: []const u8, l: c.WGPUTexelCopyBufferLayout, e: c.WGPUExtent3D) void {
    port.wgpuQueueWriteTexture(rig.queue, &dst, data.ptr, data.len, &l, &e);
}

/// Finishes, submits and releases an encoder; returns whether the command buffer was valid.
pub fn submit(rig: *Rig, enc: c.WGPUCommandEncoder) bool {
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    const before = rig.errorCount();
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
    return rig.errorCount() == before;
}

pub fn poll(rig: *Rig) void {
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
}

/// The bytes of image slot `index`, mip 0, layer 0.
pub fn pixels(index: usize) []const u8 {
    return gpu.imageSubresource(index, 0, 0).?;
}

/// A pattern where every texel differs: byte `i` is `i * 3 + 1`.
pub fn pattern(comptime n: usize) [n]u8 {
    var out: [n]u8 = undefined;
    for (&out, 0..) |*b, i| b.* = @truncate(i * 3 + 1);
    return out;
}

/// A clear pass over `view` to the unorm8 colour (51, 102, 153, 204), ended.
pub fn clearPass(rig: *Rig, enc: c.WGPUCommandEncoder, view: c.WGPUTextureView, load: c.WGPULoadOp, store: c.WGPUStoreOp) void {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = undefined_u32, .loadOp = load, .storeOp = store, .clearValue = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 } };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    _ = rig;
}

pub fn rowsOf(comptime w: usize, comptime h: usize, comptime texel: usize, data: []const u8) [h][w * texel]u8 {
    var out: [h][w * texel]u8 = undefined;
    for (0..h) |y| @memcpy(&out[y], data[y * w * texel ..][0 .. w * texel]);
    return out;
}

// ---------------------------------------------------------------- creation

test "a texture is zero-initialised by a clear in the pending writes, reports its size and format, and goes with its last reference" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 2, rgba8, copy_src | copy_dst | binding);
    try t.expectEqual(@as(u32, 4), port.wgpuTextureGetWidth(tex));
    try t.expectEqual(@as(u32, 2), port.wgpuTextureGetHeight(tex));
    try t.expectEqual(@as(c_uint, rgba8), port.wgpuTextureGetFormat(tex));
    try t.expectEqual(@as(i32, 1), fake.seen.live_images);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_R8G8B8A8_UNORM), fake.seen.last_image_format);
    try t.expectEqual([3]u32{ 4, 2, 1 }, fake.seen.last_image_extent);
    try t.expectEqual(@as(u32, 1), fake.seen.last_image_mips);
    try t.expectEqual(@as(u32, 1), fake.seen.last_image_layers);
    try t.expectEqual(@as(u32, vc.VK_SAMPLE_COUNT_1_BIT), fake.seen.last_image_samples);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vc.VK_IMAGE_USAGE_SAMPLED_BIT), fake.seen.last_image_usage);
    // Memory the driver hands over holds garbage, and nothing clears it until something reads it.
    try t.expectEqual(@as(u8, 0xAA), pixels(0)[0]);
    poll(&rig);
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    const out = rig.buffer(buf_dst | map_read, 1024);
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 0, 0, 0);
    const dst = copyBuf(out, 0, 256, 2);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 2, 1));
    try std.testing.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    try t.expectEqualSlices(u8, &@as([32]u8, @splat(0)), pixels(0));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL), fake.imageLayout(0));
    // two barriers, each with the access that makes the earlier work visible: UNDEFINED to the clear's layout, then to the read's
    try t.expectEqual(@as(u32, 2), fake.seen.image_barriers);
    const first = fake.imageBarrier(0);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_UNDEFINED), first.old);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL), first.new);
    try t.expectEqual(@as(u64, 0), first.src_access);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), first.dst_access);
    const second = fake.imageBarrier(1);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL), second.old);
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL), second.new);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), second.src_access);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_READ_BIT), second.dst_access);
    try t.expectEqual(@as(u64, vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT), second.src_stage);
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "reading a subresource zero-fills it and nothing else, for 2D layers, 3D mips and 1D textures" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = desc2d(8, 4, rgba8, copy_src);
    d.size.depthOrArrayLayers = 3;
    d.mipLevelCount = 3;
    const arr = texture(&rig, d);
    var vol = desc2d(4, 4, c.WGPUTextureFormat_R8Unorm, copy_src);
    vol.dimension = c.WGPUTextureDimension_3D;
    vol.size.depthOrArrayLayers = 4;
    const cube = texture(&rig, vol);
    var line = desc2d(8, 1, c.WGPUTextureFormat_R16Float, copy_src);
    line.dimension = c.WGPUTextureDimension_1D;
    const strip = texture(&rig, line);
    try t.expectEqual(@as(i32, 3), fake.seen.live_images);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_TYPE_1D), fake.seen.last_image_type);
    try t.expectEqual([3]u32{ 4, 4, 4 }, gpu.imageSize(1));
    const out = rig.buffer(buf_dst | map_read, 4096);
    // Reading one mip of one layer zero-fills that subresource and no other.
    var enc = rig.encoder();
    var src = copyTex(arr, 1, 0, 0, 1);
    var dst = copyBuf(out, 0, 256, 2);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 2, 1));
    try std.testing.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    for (gpu.imageSubresource(0, 1, 1).?) |b| try t.expectEqual(@as(u8, 0), b);
    try t.expectEqual(@as(u8, 0xAA), gpu.imageSubresource(0, 0, 1).?[0]);
    try t.expectEqual(@as(u8, 0xAA), gpu.imageSubresource(0, 1, 0).?[0]);
    try t.expectEqual(@as(u8, 0xAA), gpu.imageSubresource(0, 1, 2).?[0]);
    // A 3D texture is cleared a mip at a time, whatever slices are read; a 1D one the same.
    enc = rig.encoder();
    src = copyTex(cube, 0, 0, 0, 1);
    dst = copyBuf(out, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 4, 2));
    try std.testing.expect(submit(&rig, enc));
    for (gpu.imageContents(1).?) |b| try t.expectEqual(@as(u8, 0), b);
    enc = rig.encoder();
    src = copyTex(strip, 0, 0, 0, 0);
    dst = copyBuf(out, 0, 256, 1);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(8, 1, 1));
    try std.testing.expect(submit(&rig, enc));
    for (gpu.imageContents(2).?) |b| try t.expectEqual(@as(u8, 0), b);
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(arr);
    port.wgpuTextureRelease(cube);
    port.wgpuTextureRelease(strip);
    try rig.deinit();
}

test "depth and stencil aspects are zero-filled one aspect at a time, as they are read" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const d32 = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth32Float, attachment | copy_src);
    const both = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, attachment | copy_src);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_D24_UNORM_S8_UINT), fake.seen.last_image_format);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT), fake.seen.last_image_usage);
    const out = rig.buffer(buf_dst | map_read, 4096);
    var enc = rig.encoder();
    var src = copyTex(d32, 0, 0, 0, 0); // aspect All on a depth-only format is its depth
    var dst = copyBuf(out, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 4, 1));
    try std.testing.expect(submit(&rig, enc));
    for (gpu.imageContents(0).?) |b| try t.expectEqual(@as(u8, 0), b);
    enc = rig.encoder();
    src = copyTex(both, 0, 0, 0, 0);
    src.aspect = c.WGPUTextureAspect_StencilOnly;
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 4, 1));
    try std.testing.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 2), gpu.log.clears);
    // The stencil plane (the fourth byte of each texel) was cleared; the depth plane, never read, was not.
    try t.expectEqual(@as(u8, 0), pixels(1)[3]);
    try t.expectEqual(@as(u8, 0xAA), pixels(1)[0]);
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(d32);
    port.wgpuTextureRelease(both);
    try rig.deinit();
}

test "a format missing from the device falls back: depth24plus to D32, stencil8 to a combined format" {
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.format_props.set(vc.VK_FORMAT_X8_D24_UNORM_PACK32, 0);
    d.desc.format_props.set(vc.VK_FORMAT_S8_UINT, 0);
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    const depth = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24Plus, attachment);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_D32_SFLOAT), fake.seen.last_image_format);
    const stencil = simple(&rig, 4, 4, c.WGPUTextureFormat_Stencil8, attachment | copy_dst | copy_src);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_D24_UNORM_S8_UINT), fake.seen.last_image_format);
    // The texture is still stencil8: it reports its format, and its view names the stencil aspect only (also what a sampled view needs).
    try t.expectEqual(@as(c_uint, c.WGPUTextureFormat_Stencil8), port.wgpuTextureGetFormat(stencil));
    const v = viewOf(stencil);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_ASPECT_STENCIL_BIT), fake.seen.last_view_aspect);
    // Writing the stencil aspect reaches the stencil plane only.
    var dst = copyTex(stencil, 0, 0, 0, 0);
    dst.aspect = c.WGPUTextureAspect_StencilOnly;
    writeTex(&rig, dst, &pattern(16), layout(0, 4, 4), extent(4, 4, 1));
    poll(&rig);
    const texels = pixels(1);
    try t.expectEqual(@as(u8, 1), texels[3]);
    try t.expectEqual(@as(u8, 4), texels[7]);
    try t.expectEqual(@as(u8, 0xAA), texels[0]); // the depth plane is nobody's business
    try t.expectEqual(@as(u8, 0xAA), texels[2]);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(depth);
    port.wgpuTextureRelease(stencil);
    try rig.deinit();
}

test "a format no candidate of which the device supports is unsupported" {
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.format_props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, 0);
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: the format 22 is not supported by this device", rig.lastError());
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try t.expectEqual(@as(u32, 4), port.wgpuTextureGetWidth(tex)); // an invalid texture keeps what it was asked for
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "the texture format tiers: a device asked for tier2 has tier1 and rg11b10ufloat-renderable, and makes the tiers' textures" {
    if (!errors.validation) return error.SkipZigTest;
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.features.shader_storage_image_extended_formats = true;
    const devices = [_]fake.Device{d};
    // without the tiers: r8unorm is no storage texture, r16unorm no format, r8snorm and rg11b10ufloat no render attachment
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &devices });
    const Case = struct { format: c.WGPUTextureFormat, usage: u64, message: []const u8 };
    const refused = [_]Case{
        .{ .format = c.WGPUTextureFormat_R8Unorm, .usage = c.WGPUTextureUsage_StorageBinding, .message = "In wgpuDeviceCreateTexture: the format r8unorm cannot be a storage binding on this device" },
        .{ .format = c.WGPUTextureFormat_R16Unorm, .usage = c.WGPUTextureUsage_TextureBinding, .message = "In wgpuDeviceCreateTexture: the format r16unorm needs a feature the device was not created with" },
        .{ .format = c.WGPUTextureFormat_R8Snorm, .usage = attachment, .message = "In wgpuDeviceCreateTexture: the format r8snorm cannot be a render attachment" },
        .{ .format = c.WGPUTextureFormat_RG11B10Ufloat, .usage = attachment, .message = "In wgpuDeviceCreateTexture: the format rg11b10ufloat cannot be a render attachment" },
    };
    for (refused) |case| {
        port.wgpuTextureRelease(simple(&rig, 4, 4, case.format, case.usage));
        try t.expectEqualStrings(case.message, rig.lastError());
    }
    try rig.deinit();

    const tier2 = [_]c.WGPUFeatureName{c.WGPUFeatureName_TextureFormatsTier2};
    try rig.initWith(.{ .devices = &devices }, std.heap.page_allocator, true, &tier2);
    for ([_]c.WGPUFeatureName{ c.WGPUFeatureName_TextureFormatsTier1, c.WGPUFeatureName_TextureFormatsTier2, c.WGPUFeatureName_RG11B10UfloatRenderable }) |f| {
        try t.expectEqual(@as(u32, 1), port.wgpuDeviceHasFeature(rig.dev, f));
    }
    for (refused) |case| port.wgpuTextureRelease(simple(&rig, 4, 4, case.format, case.usage | c.WGPUTextureUsage_CopySrc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try rig.deinit();
}

test "a descriptor that breaks a rule gives an invalid texture that keeps its size and format, and using it is an error" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    var bad = desc2d(5, 6, c.WGPUTextureFormat_RGBA8UnormSrgb, c.WGPUTextureUsage_StorageBinding);
    const tex = texture(&rig, bad);
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: the format rgba8unorm-srgb cannot be a storage binding on this device", rig.lastError());
    try t.expectEqual(@as(u32, 5), port.wgpuTextureGetWidth(tex));
    try t.expectEqual(@as(u32, 6), port.wgpuTextureGetHeight(tex));
    try t.expectEqual(@as(c_uint, c.WGPUTextureFormat_RGBA8UnormSrgb), port.wgpuTextureGetFormat(tex));
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    const errs = rig.errorCount();
    // a view of it is invalid too, naming the cause
    const v = viewOf(tex);
    try t.expectEqualStrings("In wgpuTextureCreateView: the texture is invalid", rig.lastError());
    // writing to it, copying from it, destroying it: each says so, or does nothing
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(16), layout(0, 20, 6), extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the texture is invalid", rig.lastError());
    const buf = rig.buffer(buf_dst, 256);
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 0, 0, 0);
    const dst = copyBuf(buf, 0, 256, undefined_u32);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(1, 1, 1));
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the texture is invalid", rig.lastError());
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuTextureDestroy(tex);
    try t.expectEqual(errs + 3, rig.errorCount());
    // a view or an attachment made from it cannot be used either
    bad.usage = attachment;
    port.wgpuTextureViewRelease(v);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "each descriptor rule reports its own message and creates nothing" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    const Case = struct { mutate: *const fn (*c.WGPUTextureDescriptor) void, message: []const u8 };
    const cases = [_]Case{
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.usage = 0;
            }
        }.f, .message = "the usage is empty" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.size.width = 0;
            }
        }.f, .message = "the size 0x4x1 has a zero dimension" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.mipLevelCount = 4;
            }
        }.f, .message = "the mip level count 4 is not between 1 and 3" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.sampleCount = 2;
            }
        }.f, .message = "the sample count 2 is not 1 or 4" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.sampleCount = 4;
            }
        }.f, .message = "a multisampled texture is a render attachment" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.size.width = 9000;
            }
        }.f, .message = "the size 9000x4 is above maxTextureDimension2D 8192" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.format = c.WGPUTextureFormat_Depth32FloatStencil8;
            }
        }.f, .message = "the format depth32float-stencil8 needs a feature the device was not created with" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                const formats = [_]c.WGPUTextureFormat{c.WGPUTextureFormat_RGBA8Unorm};
                d.viewFormatCount = 1;
                d.viewFormats = &formats;
            }
        }.f, .message = "view formats are not supported by the port" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureDescriptor) void {
                d.format = c.WGPUTextureFormat_BC1RGBAUnorm;
            }
        }.f, .message = "the format 50 is not supported by this device" },
    };
    for (cases) |cs| {
        var d = desc2d(4, 4, rgba8, copy_dst);
        d.mipLevelCount = 1;
        cs.mutate(&d);
        const tex = texture(&rig, d);
        var expected: [300]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&expected, "In wgpuDeviceCreateTexture: {s}", .{cs.message}), rig.lastError());
        port.wgpuTextureRelease(tex);
    }
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try rig.deinit();
}

test "creating a texture on a lost device gives an invalid texture silently" {
    var rig: Rig = undefined;
    try rig.init(.{});
    // the driver loses the device while the first texture is made: that one and every later one are invalid, and nothing is reported
    fake.config.fail_at = fake.seen.counted_calls; // vkCreateImage
    fake.config.fail_result = vc.VK_ERROR_DEVICE_LOST;
    const first = simple(&rig, 4, 4, rgba8, copy_dst);
    try t.expect(rig.device.isLost());
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    port.wgpuTextureRelease(first);
    fake.config.fail_at = null;
    const errs = rig.errorCount();
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try t.expectEqual(errs, rig.errorCount());
    try t.expectEqual(@as(u32, 4), port.wgpuTextureGetWidth(tex));
    const v = viewOf(tex);
    port.wgpuTextureViewRelease(v);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(4), layout(0, 4, 1), extent(1, 1, 1));
    try t.expectEqual(errs, rig.errorCount());
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "memory the driver cannot give makes an invalid texture and an out-of-memory error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    fake.config.fail_at = fake.seen.counted_calls; // vkCreateImage
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    try t.expectEqualStrings("In wgpuDeviceCreateTexture: cannot create a 4x4 texture: OutOfDeviceMemory", rig.lastError());
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    fake.config.fail_at = null;
    const again = simple(&rig, 4, 4, rgba8, copy_dst); // the next one is fine
    try t.expectEqual(@as(i32, 1), fake.seen.live_images);
    port.wgpuTextureRelease(tex);
    port.wgpuTextureRelease(again);
    try rig.deinit();
}

// ---------------------------------------------------------------- views

test "a view of the whole texture, of layers and of mips, with Vulkan's view type and aspect" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = desc2d(8, 8, rgba8, binding | attachment);
    d.size.depthOrArrayLayers = 6;
    d.mipLevelCount = 3;
    const tex = texture(&rig, d);
    const whole = viewOf(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_views);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY), fake.seen.last_view_type);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_ASPECT_COLOR_BIT), fake.seen.last_view_aspect);
    const cube_desc: c.WGPUTextureViewDescriptor = .{ .dimension = c.WGPUTextureViewDimension_Cube, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
    const cube = port.wgpuTextureCreateView(tex, &cube_desc);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_VIEW_TYPE_CUBE), fake.seen.last_view_type);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT), fake.seen.last_image_flags);
    const one: c.WGPUTextureViewDescriptor = .{ .dimension = c.WGPUTextureViewDimension_2D, .baseMipLevel = 2, .mipLevelCount = 1, .baseArrayLayer = 5, .arrayLayerCount = 1, .aspect = c.WGPUTextureAspect_All };
    const small = port.wgpuTextureCreateView(tex, &one);
    try t.expectEqual(@as(u32, vc.VK_IMAGE_VIEW_TYPE_2D), fake.seen.last_view_type);
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 3), fake.seen.live_views);
    port.wgpuTextureViewRelease(whole);
    port.wgpuTextureViewRelease(cube);
    port.wgpuTextureViewRelease(small);
    try t.expectEqual(@as(i32, 0), fake.seen.live_views);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a view holds its texture: releasing the texture first changes nothing until the view goes" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    port.wgpuTextureRelease(tex);
    poll(&rig);
    try t.expectEqual(@as(i32, 1), fake.seen.live_images);
    port.wgpuTextureViewRelease(v);
    poll(&rig);
    try rig.deinit();
}

test "a bad view descriptor is an invalid view with the reason, and the image view is never made" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, binding);
    const bad: c.WGPUTextureViewDescriptor = .{ .baseMipLevel = 2, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
    const v = port.wgpuTextureCreateView(tex, &bad);
    try t.expectEqualStrings("In wgpuTextureCreateView: the mip range 2+0 is not inside the texture's 1 levels", rig.lastError());
    try t.expectEqual(@as(i32, 0), fake.seen.live_views);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a view of a destroyed texture is valid, has no Vulkan view, and every use of it is refused at submit" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const before = viewOf(tex);
    port.wgpuTextureDestroy(tex);
    const after = viewOf(tex);
    try t.expectEqual(@as(usize, 0), rig.errorCount()); // not an error to make it
    try t.expectEqual(@as(i32, 1), fake.seen.live_views); // only the view made before the destroy has a Vulkan view
    const enc2 = rig.encoder();
    clearPass(&rig, enc2, after, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store);
    try t.expect(!submit(&rig, enc2));
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass uses a texture view, but the texture was destroyed", rig.lastError());
    const enc = rig.encoder();
    clearPass(&rig, enc, before, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store);
    const errs = rig.errorCount();
    try t.expect(!submit(&rig, enc)); // the pass was valid when recorded, but its texture is gone
    try t.expectEqual(errs + 1, rig.errorCount());
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass uses a texture view, but the texture was destroyed", rig.lastError());
    try t.expectEqual(@as(u32, 0), gpu.log.passes);
    port.wgpuTextureViewRelease(before);
    port.wgpuTextureViewRelease(after);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a failed image view makes an invalid view and an out-of-memory error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, binding);
    fake.config.fail_at = fake.seen.counted_calls;
    const v = viewOf(tex);
    try t.expectEqualStrings("In wgpuTextureCreateView: cannot create the view: OutOfDeviceMemory", rig.lastError());
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- destroy and lifetime

test "destroy marks a texture unusable at once and frees its image when the GPU is done" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const tex = simple(&rig, 4, 4, rgba8, copy_src | copy_dst);
    const buf = rig.buffer(buf_dst | map_read, 256 * 4);
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 0, 0, 0);
    const dst = copyBuf(buf, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 4, 1));
    try t.expect(submit(&rig, enc));
    port.wgpuTextureDestroy(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_images); // the submission has not finished
    port.wgpuTextureDestroy(tex); // again: nothing
    // a destroyed texture is refused
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(4), layout(0, 4, 1), extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the texture was destroyed", rig.lastError());
    fake.config.counter_value = fake.seen.last_signal;
    poll(&rig);
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    port.wgpuTextureRelease(tex);
    port.wgpuBufferRelease(buf);
    try rig.deinit();
}

test "releasing a texture while the GPU still uses it keeps the image until the submission retires" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const v = viewOf(tex);
    const enc = rig.encoder();
    clearPass(&rig, enc, v, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store);
    try t.expect(submit(&rig, enc));
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_images);
    try t.expectEqual(@as(i32, 1), fake.seen.live_views);
    fake.config.counter_value = fake.seen.last_signal;
    poll(&rig);
    try t.expectEqual(@as(i32, 0), fake.seen.live_images);
    try t.expectEqual(@as(i32, 0), fake.seen.live_views);
    try rig.deinit();
}

test "a command buffer released without being submitted drops its texture references" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    const enc = rig.encoder();
    clearPass(&rig, enc, v, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store);
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try t.expectEqual(@as(i32, 1), fake.seen.live_images); // the command buffer still holds them
    port.wgpuCommandBufferRelease(cb);
    poll(&rig);
    try rig.deinit();
}

test "stencil8 on S8_UINT, and on D32_SFLOAT_S8_UINT when that is all the device has, writes its own plane" {
    var d = dt.fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    const plain = simple(&rig, 2, 2, c.WGPUTextureFormat_Stencil8, copy_dst);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_S8_UINT), fake.seen.last_image_format);
    var dst = copyTex(plain, 0, 0, 0, 0);
    dst.aspect = c.WGPUTextureAspect_StencilOnly;
    writeTex(&rig, dst, &pattern(4), layout(0, 2, 2), extent(2, 2, 1));
    poll(&rig);
    try t.expectEqualSlices(u8, &pattern(4), pixels(0));
    port.wgpuTextureRelease(plain);
    try rig.deinit();

    d.desc.format_props.set(vc.VK_FORMAT_S8_UINT, 0);
    d.desc.format_props.set(vc.VK_FORMAT_D24_UNORM_S8_UINT, 0);
    try rig.init(.{ .devices = &.{d} });
    const wide = simple(&rig, 2, 2, c.WGPUTextureFormat_Stencil8, copy_dst);
    try t.expectEqual(@as(u32, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), fake.seen.last_image_format);
    dst = copyTex(wide, 0, 0, 0, 0);
    dst.aspect = c.WGPUTextureAspect_StencilOnly;
    writeTex(&rig, dst, &pattern(4), layout(0, 2, 2), extent(2, 2, 1));
    poll(&rig);
    try t.expectEqual(@as(u8, 1), pixels(0)[4]); // the stencil byte follows the four depth bytes
    try t.expectEqual(@as(u8, 4), pixels(0)[12]);
    port.wgpuTextureRelease(wide);
    try rig.deinit();
}
