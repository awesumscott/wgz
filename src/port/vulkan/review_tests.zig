//! Lazy initialisation of textures (a texture starts uninitialised, a discard makes a subresource uninitialised, and the first
//! use that reads it zero-fills it), a view racing a destroy, and the copy and view rules the review of slice c1 found wrong.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
const ct = @import("copy_tests.zig");
const port = @import("../port.zig");

const t = std.testing;
const vc = vk.c;
const Rig = bt.Rig;
const process = c.WGPUCallbackMode_AllowProcessEvents;

const rgba8 = tt.rgba8;
const copy_src = tt.copy_src;
const copy_dst = tt.copy_dst;
const binding = tt.binding;
const attachment = tt.attachment;
const buf_dst = tt.buf_dst;
const map_read = tt.map_read;
const undefined_u32 = tt.undefined_u32;
const simple = tt.simple;
const copyTex = tt.copyTex;
const copyBuf = tt.copyBuf;
const extent = tt.extent;
const layout = tt.layout;
const writeTex = tt.writeTex;
const submit = tt.submit;
const poll = tt.poll;
const pixels = tt.pixels;
const pattern = tt.pattern;
const viewOf = tt.viewOf;

fn passOf(rig: *Rig, view: c.WGPUTextureView, load: c.WGPULoadOp, store: c.WGPUStoreOp) bool {
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = undefined_u32, .loadOp = load, .storeOp = store, .clearValue = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 } };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    return submit(rig, enc);
}

fn readBack(rig: *Rig, tex: c.WGPUTexture, out: c.WGPUBuffer, w: u32, h: u32) bool {
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 0, 0, 0);
    const dst = copyBuf(out, 0, 256, h);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(w, h, 1));
    return submit(rig, enc);
}

// ---------------------------------------------------------------- lazy initialisation

test "a texture fully written before any read is never cleared" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(64), layout(0, 16, 4), extent(4, 4, 1));
    poll(&rig);
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    try t.expectEqualSlices(u8, &pattern(64), pixels(0));
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a texture nothing uses is never cleared either" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    poll(&rig);
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a partial copy into an uninitialised subresource zero-fills the rest first" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    writeTex(&rig, copyTex(tex, 0, 1, 1, 0), &pattern(16), layout(0, 8, 2), extent(2, 2, 1));
    poll(&rig);
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    const px = pixels(0);
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), px[0..16]);
    try t.expectEqualSlices(u8, &@as([4]u8, @splat(0)), px[16..20]);
    try t.expectEqualSlices(u8, pattern(16)[0..8], px[20..28]);
    try t.expectEqualSlices(u8, pattern(16)[8..16], px[36..44]);
    // now initialised: a second partial write clears nothing
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(16), layout(0, 8, 2), extent(2, 2, 1));
    poll(&rig);
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a whole-subresource copy initialises it without a clear, a partial one on another mip clears only that mip" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    d.mipLevelCount = 2;
    const tex = tt.texture(&rig, d);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(64), layout(0, 16, 4), extent(4, 4, 1));
    writeTex(&rig, copyTex(tex, 1, 0, 0, 0), &pattern(4), layout(0, 4, 1), extent(1, 1, 1));
    poll(&rig);
    try t.expectEqual(@as(u32, 1), gpu.log.clears); // mip 1 only
    try t.expectEqualSlices(u8, &pattern(64), gpu.imageSubresource(0, 0, 0).?);
    try t.expectEqualSlices(u8, pattern(4)[0..4], gpu.imageSubresource(0, 1, 0).?[0..4]);
    try t.expectEqual(@as(u8, 0), gpu.imageSubresource(0, 1, 0).?[4]);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a discarded attachment loaded by the next pass reads zero, by a rewritten load op and no clear command" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    const out = rig.buffer(buf_dst | map_read, 1024);
    try t.expect(passOf(&rig, v, c.WGPULoadOp_Clear, c.WGPUStoreOp_Discard));
    try t.expectEqual(@as(u32, 1), gpu.log.discards);
    try t.expect(passOf(&rig, v, c.WGPULoadOp_Load, c.WGPUStoreOp_Store));
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    try t.expectEqual(@as(u32, 2), gpu.log.pass_clears); // the second pass's load became a zero clear
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), pixels(0));
    port.wgpuBufferRelease(out);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a discarded attachment copied out reads zero, by one clear before the copy" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    const out = rig.buffer(buf_dst | map_read, 1024);
    try t.expect(passOf(&rig, v, c.WGPULoadOp_Clear, c.WGPUStoreOp_Discard));
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0xDD)), pixels(0)); // the fake poisons what Vulkan may drop
    try t.expect(readBack(&rig, tex, out, 2, 2));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    var rec: bt.MapRecord = .{};
    rig.map(out, c.WGPUMapMode_Read, 0, 1024, &rec, process);
    rig.pump();
    try t.expectEqual(@as(u8, 0), Rig.bytes(out, 0, 1024).?[0]);
    try t.expectEqual(@as(u8, 0), Rig.bytes(out, 0, 1024).?[256 + 7]);
    port.wgpuBufferUnmap(out);
    // initialised now: reading again clears nothing
    try t.expect(readBack(&rig, tex, out, 2, 2));
    try t.expectEqual(@as(u32, 1), gpu.log.clears);
    port.wgpuBufferRelease(out);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a stored attachment loaded by the next pass keeps its data" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    try t.expect(passOf(&rig, v, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    try t.expect(passOf(&rig, v, c.WGPULoadOp_Load, c.WGPUStoreOp_Store));
    try t.expectEqual(@as(u32, 1), gpu.log.pass_clears); // the load stayed a load
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, pixels(0)[0..4]);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "loading an attachment nothing ever wrote reads zero, and the layer or mip next to it is not touched" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(2, 2, rgba8, attachment | copy_src);
    d.size.depthOrArrayLayers = 2;
    const tex = tt.texture(&rig, d);
    const l0 = port.wgpuTextureCreateView(tex, &.{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 1, .arrayLayerCount = 1 });
    const l1 = port.wgpuTextureCreateView(tex, &.{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 1, .arrayLayerCount = 1, .baseArrayLayer = 1 });
    try t.expect(passOf(&rig, l0, c.WGPULoadOp_Clear, c.WGPUStoreOp_Store));
    try t.expect(passOf(&rig, l1, c.WGPULoadOp_Load, c.WGPUStoreOp_Store));
    try t.expectEqual(@as(u32, 2), gpu.log.pass_clears); // layer 0 cleared, layer 1 loaded as zeros
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, gpu.imageSubresource(0, 0, 0).?[0..4]);
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0)), gpu.imageSubresource(0, 0, 1).?);
    port.wgpuTextureViewRelease(l0);
    port.wgpuTextureViewRelease(l1);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a read of many layers clears each run of uninitialised ones, however many runs there are" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    d.size.depthOrArrayLayers = 40;
    const tex = tt.texture(&rig, d);
    const out = rig.buffer(buf_dst | map_read, 256 * 4 * 40);
    // the even layers hold data (written whole, so never cleared); the odd ones are 20 separate runs
    for (0..20) |k| writeTex(&rig, copyTex(tex, 0, 0, 0, @intCast(2 * k)), &pattern(64), layout(0, 16, 4), extent(4, 4, 1));
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 0, 0, 0);
    const dst = copyBuf(out, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &extent(4, 4, 40));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 20), gpu.log.clears);
    for (0..40) |layer| {
        const px = gpu.imageSubresource(0, 0, @intCast(layer)).?;
        if (layer % 2 == 0) try t.expectEqualSlices(u8, &pattern(64), px) else try t.expectEqualSlices(u8, &@as([64]u8, @splat(0)), px);
    }
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "depth and stencil textures initialise each aspect on first read" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const ds = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth24PlusStencil8, copy_src | copy_dst);
    var stencil = copyTex(ds, 0, 0, 0, 0);
    stencil.aspect = c.WGPUTextureAspect_StencilOnly;
    writeTex(&rig, stencil, &pattern(4), layout(0, 2, 2), extent(2, 2, 1));
    poll(&rig);
    // The stencil aspect was written whole, the depth aspect never: reading depth is not allowed on this format, so nothing clears
    // it yet, but a read of the stencil aspect finds the written data.
    try t.expectEqual(@as(u32, 0), gpu.log.clears);
    try t.expectEqual(@as(u8, 1), pixels(0)[3]);
    port.wgpuTextureRelease(ds);
    try rig.deinit();
}

// ---------------------------------------------------------------- a view racing a destroy

const Race = struct {
    var device_mutex: *const object.Mutex = undefined;
    var victim: c.WGPUTexture = null;
    var injecting = false;
    var fired: u32 = 0;

    fn hook(m: *const object.Mutex) void {
        if (m != device_mutex or injecting) return;
        injecting = true;
        defer injecting = false;
        fired += 1;
        port.wgpuTextureDestroy(victim);
        object.lock_hook = null; // once
    }
};

test "a texture destroyed while its view is being made gives a valid view that submit rejects" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment);
    Race.device_mutex = &rig.device.mutex;
    Race.victim = tex;
    Race.fired = 0;
    object.lock_hook = Race.hook;
    defer object.lock_hook = null;
    const v = viewOf(tex);
    try t.expectEqual(@as(u32, 1), Race.fired);
    try t.expectEqual(@as(usize, 0), rig.errorCount()); // a view of a destroyed texture is valid
    try t.expectEqual(@as(i32, 0), fake.seen.live_views); // and has no Vulkan view
    const enc = rig.encoder();
    const att: c.WGPURenderPassColorAttachment = .{ .view = v, .depthSlice = undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Store };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expect(!submit(&rig, enc));
    try t.expectEqualStrings("In wgpuQueueSubmit: a render pass uses a texture view, but the texture was destroyed", rig.lastError());
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

// ---------------------------------------------------------------- copy and view rules

test "aspect All names the one aspect of a single-aspect format" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = rig.device.adapter.hal.vulkan.desc.format_props;
    _ = &d;
    const all = c.WGPUTextureAspect_All;
    const s8 = simple(&rig, 2, 2, c.WGPUTextureFormat_Stencil8, copy_dst | copy_src);
    const d16 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth16Unorm, copy_dst | copy_src);
    const d32 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth32Float, copy_dst | copy_src);
    const d24 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth24Plus, copy_dst | copy_src);
    const buf = rig.buffer(tt.buf_src | buf_dst, 1024);
    try t.expectEqualStrings("", ct.writeError(&rig, s8, 0, .{ 0, 0, 0 }, all, 4, layout(0, 2, 2), extent(2, 2, 1)));
    try t.expectEqualStrings("", ct.writeError(&rig, d16, 0, .{ 0, 0, 0 }, c.WGPUTextureAspect_Undefined, 8, layout(0, 4, 2), extent(2, 2, 1)));
    try t.expect(std.mem.indexOf(u8, ct.writeError(&rig, d32, 0, .{ 0, 0, 0 }, all, 16, layout(0, 8, 2), extent(2, 2, 1)), "cannot be written") != null);
    try t.expectEqualStrings("", ct.bufferCopyError(&rig, true, buf, copyBuf(buf, 0, 256, 2), s8, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)));
    try t.expectEqualStrings("", ct.bufferCopyError(&rig, false, buf, copyBuf(buf, 0, 256, 2), s8, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)));
    try t.expectEqualStrings("", ct.bufferCopyError(&rig, true, buf, copyBuf(buf, 0, 256, 2), d16, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)));
    try t.expectEqualStrings("", ct.bufferCopyError(&rig, true, buf, copyBuf(buf, 0, 256, 2), d32, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)));
    try t.expect(std.mem.indexOf(u8, ct.bufferCopyError(&rig, false, buf, copyBuf(buf, 0, 256, 2), d32, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)), "cannot be copied") != null);
    try t.expect(std.mem.indexOf(u8, ct.bufferCopyError(&rig, true, buf, copyBuf(buf, 0, 256, 2), d24, 0, .{ 0, 0, 0 }, all, extent(2, 2, 1)), "cannot be copied") != null);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(s8);
    port.wgpuTextureRelease(d16);
    port.wgpuTextureRelease(d32);
    port.wgpuTextureRelease(d24);
    try rig.deinit();
}

test "stencil8 on a combined Vulkan format copies the stencil aspect only, whatever aspect the call names" {
    var d = @import("driver_tests.zig").fakeDevice("gpu", vc.VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU);
    d.desc.format_props.set(vc.VK_FORMAT_S8_UINT, 0);
    var rig: Rig = undefined;
    try rig.init(.{ .devices = &.{d} });
    const tex = simple(&rig, 2, 2, c.WGPUTextureFormat_Stencil8, copy_dst | copy_src);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(4), layout(0, 2, 2), extent(2, 2, 1));
    try t.expectEqual(@as(u32, vc.VK_IMAGE_ASPECT_STENCIL_BIT), fake.seen.last_copy_aspect);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a copy needs the bytes the spec's formula says, also for an empty width" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    const all = c.WGPUTextureAspect_All;
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the copy needs 512 bytes at offset 0 but there are 300", ct.writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 300, layout(0, 256, 4), extent(0, 3, 1)));
    try t.expectEqualStrings("", ct.writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 512, layout(0, 256, 4), extent(0, 3, 1)));
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "texture to texture copies between formats that differ only in sRGB, not between other formats" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = simple(&rig, 2, 2, rgba8, copy_src);
    const b = simple(&rig, 2, 2, c.WGPUTextureFormat_RGBA8UnormSrgb, copy_dst);
    const bgra = simple(&rig, 2, 2, c.WGPUTextureFormat_BGRA8Unorm, copy_dst);
    var enc = rig.encoder();
    var s = copyTex(a, 0, 0, 0, 0);
    var d = copyTex(b, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(2, 2, 1));
    try t.expectEqualStrings("", ct.finishError(&rig, enc));
    enc = rig.encoder();
    d = copyTex(bgra, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(2, 2, 1));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the textures have different formats", ct.finishError(&rig, enc));
    // and the copy that was allowed runs
    enc = rig.encoder();
    d = copyTex(b, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(2, 2, 1));
    const errs = rig.errorCount();
    try t.expect(submit(&rig, enc));
    try t.expectEqual(errs, rig.errorCount());
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    port.wgpuTextureRelease(bgra);
    try rig.deinit();
}

test "within one 3D texture a copy between slices of the same mip is invalid, between mips it is not" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var vd = tt.desc2d(4, 4, c.WGPUTextureFormat_R8Unorm, copy_dst | copy_src);
    vd.dimension = c.WGPUTextureDimension_3D;
    vd.size.depthOrArrayLayers = 4;
    vd.mipLevelCount = 2;
    const vol = tt.texture(&rig, vd);
    var enc = rig.encoder();
    var s = copyTex(vol, 0, 0, 0, 0);
    var d = copyTex(vol, 0, 0, 0, 2);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the source and destination are the same texels of one texture", ct.finishError(&rig, enc));
    enc = rig.encoder();
    d = copyTex(vol, 1, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(1, 1, 1));
    try t.expectEqualStrings("", ct.finishError(&rig, enc));
    port.wgpuTextureRelease(vol);
    try rig.deinit();
}

test "the buffer's row and image strides are left to Vulkan when the copy has one row or one image" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    const buf = rig.buffer(tt.buf_src | buf_dst, 4096);
    const all = c.WGPUTextureAspect_All;
    // one row, a stride only a 32-bit count of bytes can hold
    var enc = rig.encoder();
    var ti = copyTex(tex, 0, 0, 0, 0);
    var bi = copyBuf(buf, 0, 0xFFFFFF00, 7);
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &bi, &ti, &extent(4, 1, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 0), fake.seen.last_copy_row_length);
    try t.expectEqual(@as(u32, 0), fake.seen.last_copy_image_height);
    // several rows of one image: the row stride matters, the image height does not
    enc = rig.encoder();
    bi = copyBuf(buf, 0, 256, 4);
    ti.aspect = all;
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &bi, &extent(4, 2, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 64), fake.seen.last_copy_row_length);
    try t.expectEqual(@as(u32, 0), fake.seen.last_copy_image_height);
    // several images: both strides matter
    enc = rig.encoder();
    var layered = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    layered.size.depthOrArrayLayers = 2;
    const arr = tt.texture(&rig, layered);
    ti = copyTex(arr, 0, 0, 0, 0);
    bi = copyBuf(buf, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &bi, &extent(4, 2, 2));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 64), fake.seen.last_copy_row_length);
    try t.expectEqual(@as(u32, 4), fake.seen.last_copy_image_height);
    port.wgpuTextureRelease(arr);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a depth-only or stencil-only view may name the aspect's own format" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, binding | attachment);
    const stencil = port.wgpuTextureCreateView(tex, &.{ .format = c.WGPUTextureFormat_Stencil8, .aspect = c.WGPUTextureAspect_StencilOnly, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 });
    const depth = port.wgpuTextureCreateView(tex, &.{ .format = c.WGPUTextureFormat_Depth24Plus, .aspect = c.WGPUTextureAspect_DepthOnly, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 });
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 2), fake.seen.live_views);
    // a format that is not the aspect's, or an aspect that is not the format's, is still refused
    const wrong = port.wgpuTextureCreateView(tex, &.{ .format = c.WGPUTextureFormat_Depth32Float, .aspect = c.WGPUTextureAspect_DepthOnly, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 });
    try t.expectEqual(@as(usize, 1), rig.errorCount());
    const swapped = port.wgpuTextureCreateView(tex, &.{ .format = c.WGPUTextureFormat_Stencil8, .aspect = c.WGPUTextureAspect_DepthOnly, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 });
    try t.expectEqual(@as(usize, 2), rig.errorCount());
    port.wgpuTextureViewRelease(stencil);
    port.wgpuTextureViewRelease(depth);
    port.wgpuTextureViewRelease(wrong);
    port.wgpuTextureViewRelease(swapped);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}
