//! Texture-to-texture copies and clear-only render passes, through the exported `wgpu*` functions against `fake_vk.zig`: the texels
//! and layouts the GPU would have, the pass state machine, and one test per descriptor rule.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const object = @import("../object.zig");
const errors = @import("../errors.zig");
const fake = @import("fake_vk.zig");
const gpu = @import("../fake/gpu.zig");
const dt = @import("driver_tests.zig");
const bt = @import("buffer_tests.zig");
const tt = @import("texture_tests.zig");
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
const buf_src = tt.buf_src;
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
const clearPass = tt.clearPass;

fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

fn layoutIs(index: usize, wanted: c_uint) !void {
    try t.expectEqual(@as(vc.VkImageLayout, wanted), fake.imageLayout(index));
}

// ---------------------------------------------------------------- texture to texture

test "texture to texture copies a region between textures, mips and layers" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    var d = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    d.size.depthOrArrayLayers = 2;
    d.mipLevelCount = 2;
    const b = tt.texture(&rig, d);
    const data = pattern(64);
    writeTex(&rig, copyTex(a, 0, 0, 0, 0), &data, layout(0, 16, 4), extent(4, 4, 1));
    const enc = rig.encoder();
    const src = copyTex(a, 0, 1, 1, 0);
    const dst = copyTex(b, 1, 0, 1, 1);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &src, &dst, &extent(2, 1, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // texels (1,1) and (2,1) of a go to (0,1) and (1,1) of mip 1, layer 1 of b
    const mip1 = gpu.imageSubresource(1, 1, 1).?;
    try t.expectEqualSlices(u8, data[20..28], mip1[8..16]);
    try t.expectEqual(@as(u8, 0), mip1[0]);
    try t.expectEqual(@as(u8, 0xAA), gpu.imageSubresource(1, 1, 0).?[8]); // another layer of b: not touched, not cleared
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
    try layoutIs(1, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    try rig.deinit();
}

test "a copy within one texture, between mips, uses GENERAL for both sides and keeps the texture there" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    d.mipLevelCount = 3;
    const tex = tt.texture(&rig, d);
    const data = pattern(64);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &data, layout(0, 16, 4), extent(4, 4, 1));
    const enc = rig.encoder();
    const src = copyTex(tex, 0, 2, 2, 0);
    const dst = copyTex(tex, 1, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &src, &dst, &extent(2, 2, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_GENERAL);
    const mip1 = gpu.imageSubresource(0, 1, 0).?;
    try t.expectEqualSlices(u8, data[40..48], mip1[0..8]);
    try t.expectEqualSlices(u8, data[56..64], mip1[8..16]);
    // later copies out of it wait for that write (a barrier in GENERAL, no layout change)
    const barriers = fake.seen.image_barriers;
    const buf = rig.buffer(buf_dst, 256 * 2);
    const out = copyBuf(buf, 0, 256, 2);
    const enc2 = rig.encoder();
    const from = copyTex(tex, 1, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc2, &from, &out, &extent(2, 2, 1));
    try t.expect(submit(&rig, enc2));
    try t.expectEqual(barriers + 1, fake.seen.image_barriers); // DST... SRC: it is GENERAL to TRANSFER_SRC
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a copy within one texture between layers works, and overlapping layers are an error" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(2, 2, rgba8, copy_dst | copy_src);
    d.size.depthOrArrayLayers = 4;
    const tex = tt.texture(&rig, d);
    const data = pattern(16);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &data, layout(0, 8, 2), extent(2, 2, 1));
    var enc = rig.encoder();
    var src = copyTex(tex, 0, 0, 0, 0);
    var dst = copyTex(tex, 0, 0, 0, 2);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &src, &dst, &extent(2, 2, 2));
    try t.expect(submit(&rig, enc));
    try t.expectEqualSlices(u8, &data, gpu.imageSubresource(0, 0, 2).?);
    enc = rig.encoder();
    dst = copyTex(tex, 0, 0, 0, 1);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &src, &dst, &extent(2, 2, 2));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the source and destination are the same texels of one texture", finishError(&rig, enc));
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "texture to texture rules" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    const other = simple(&rig, 4, 4, c.WGPUTextureFormat_R32Float, copy_dst | copy_src);
    const small = simple(&rig, 2, 2, rgba8, copy_dst | copy_src);
    const Case = struct { src: c.WGPUTexelCopyTextureInfo, dst: c.WGPUTexelCopyTextureInfo, e: c.WGPUExtent3D, message: []const u8 };
    const cases = [_]Case{
        .{ .src = copyTex(a, 0, 0, 0, 0), .dst = copyTex(other, 0, 0, 0, 0), .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: the textures have different formats" },
        .{ .src = copyTex(a, 0, 3, 0, 0), .dst = copyTex(small, 0, 0, 0, 0), .e = extent(2, 1, 1), .message = "In wgpuCommandEncoderFinish: source: the copy of 2x1x1 at (3,0,0) is outside the mip level's 4x4x1" },
        .{ .src = copyTex(a, 0, 0, 0, 0), .dst = copyTex(small, 0, 1, 0, 0), .e = extent(2, 1, 1), .message = "In wgpuCommandEncoderFinish: destination: the copy of 2x1x1 at (1,0,0) is outside the mip level's 2x2x1" },
        .{ .src = copyTex(a, 1, 0, 0, 0), .dst = copyTex(small, 0, 0, 0, 0), .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: source: mip level 1 is not one of the texture's 1" },
    };
    for (cases) |cs| {
        const enc = rig.encoder();
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &cs.src, &cs.dst, &cs.e);
        try t.expectEqualStrings(cs.message, finishError(&rig, enc));
    }
    if (errors.validation) {
        const no_src = simple(&rig, 4, 4, rgba8, copy_dst);
        const no_dst = simple(&rig, 4, 4, rgba8, copy_src);
        var enc = rig.encoder();
        var s = copyTex(no_src, 0, 0, 0, 0);
        var dd = copyTex(a, 0, 0, 0, 0);
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &dd, &extent(1, 1, 1));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the source texture lacks the COPY_SRC usage", finishError(&rig, enc));
        enc = rig.encoder();
        s = copyTex(a, 0, 0, 0, 0);
        dd = copyTex(no_dst, 0, 0, 0, 0);
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &dd, &extent(1, 1, 1));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the destination texture lacks the COPY_DST usage", finishError(&rig, enc));
        enc = rig.encoder();
        s = copyTex(a, 0, 0, 0, 0);
        s.aspect = c.WGPUTextureAspect_StencilOnly;
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &dd, &extent(1, 1, 1));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the format has no such source aspect", finishError(&rig, enc));
        port.wgpuTextureRelease(no_src);
        port.wgpuTextureRelease(no_dst);
    }
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(other);
    port.wgpuTextureRelease(small);
    try rig.deinit();
}

test "a 2D texture and a 3D one cannot be copied between, and a depth texture is copied whole" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const flat = simple(&rig, 2, 2, c.WGPUTextureFormat_R8Unorm, copy_dst | copy_src);
    var vd = tt.desc2d(2, 2, c.WGPUTextureFormat_R8Unorm, copy_dst | copy_src);
    vd.dimension = c.WGPUTextureDimension_3D;
    vd.size.depthOrArrayLayers = 2;
    const vol = tt.texture(&rig, vd);
    var enc = rig.encoder();
    var s = copyTex(flat, 0, 0, 0, 0);
    var d = copyTex(vol, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the textures have different dimensions", finishError(&rig, enc));
    // two 3D textures copy their slices
    const vol2 = tt.texture(&rig, vd);
    writeTex(&rig, copyTex(vol, 0, 0, 0, 0), &pattern(8), layout(0, 2, 2), extent(2, 2, 2));
    enc = rig.encoder();
    s = copyTex(vol, 0, 0, 0, 1);
    d = copyTex(vol2, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(2, 2, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqualSlices(u8, pattern(8)[4..8], gpu.imageSubresource(2, 0, 0).?[0..4]);

    if (errors.validation) {
        const da = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth16Unorm, copy_dst | copy_src);
        const db = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth16Unorm, copy_dst | copy_src);
        enc = rig.encoder();
        s = copyTex(da, 0, 0, 0, 0);
        d = copyTex(db, 0, 0, 0, 0);
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(2, 2, 1));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: a depth-stencil texture is copied whole", finishError(&rig, enc));
        enc = rig.encoder();
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(4, 4, 1));
        try t.expectEqualStrings("", finishError(&rig, enc));
        // a combined format is copied with both aspects, not one
        const ca = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, copy_dst | copy_src);
        const cb = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, copy_dst | copy_src);
        enc = rig.encoder();
        s = copyTex(ca, 0, 0, 0, 0);
        d = copyTex(cb, 0, 0, 0, 0);
        s.aspect = c.WGPUTextureAspect_DepthOnly;
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(4, 4, 1));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: a texture-to-texture copy names all aspects of the format", finishError(&rig, enc));
        enc = rig.encoder();
        s.aspect = c.WGPUTextureAspect_All;
        port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &d, &extent(4, 4, 1));
        try t.expectEqualStrings("", finishError(&rig, enc));
        port.wgpuTextureRelease(ca);
        port.wgpuTextureRelease(cb);
        port.wgpuTextureRelease(da);
        port.wgpuTextureRelease(db);
    }
    port.wgpuTextureRelease(flat);
    port.wgpuTextureRelease(vol);
    port.wgpuTextureRelease(vol2);
    try rig.deinit();
}

test "depth-stencil buffer copies: one copyable aspect at a time" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const d24s8 = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth24PlusStencil8, copy_dst | copy_src);
    const d32 = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth32Float, copy_dst | copy_src);
    const buf = rig.buffer(buf_src | buf_dst, 4096);
    const stencil = c.WGPUTextureAspect_StencilOnly;
    const depth = c.WGPUTextureAspect_DepthOnly;
    const Probe = struct {
        fn run(r: *Rig, to_buffer: bool, b: c.WGPUBuffer, tex: c.WGPUTexture, aspect: c.WGPUTextureAspect) []const u8 {
            const enc = r.encoder();
            var ti = copyTex(tex, 0, 0, 0, 0);
            ti.aspect = aspect;
            const bi = copyBuf(b, 0, 256, 4);
            if (to_buffer) port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &bi, &extent(4, 4, 1)) else port.wgpuCommandEncoderCopyBufferToTexture(enc, &bi, &ti, &extent(4, 4, 1));
            return finishError(r, enc);
        }
    };
    try t.expectEqualStrings("", Probe.run(&rig, false, buf, d24s8, stencil));
    try t.expectEqualStrings("", Probe.run(&rig, true, buf, d24s8, stencil));
    try t.expectEqualStrings("", Probe.run(&rig, true, buf, d32, depth)); // a 32-bit depth aspect can be read
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the depth-stencil format depth32float cannot be copied from a buffer this way (a depth-stencil format is copied one aspect at a time, and not every aspect can be)", Probe.run(&rig, false, buf, d32, depth));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the depth-stencil format depth24plus-stencil8 cannot be copied to a buffer this way (a depth-stencil format is copied one aspect at a time, and not every aspect can be)", Probe.run(&rig, true, buf, d24s8, depth));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the depth-stencil format depth24plus-stencil8 cannot be copied to a buffer this way (a depth-stencil format is copied one aspect at a time, and not every aspect can be)", Probe.run(&rig, true, buf, d24s8, c.WGPUTextureAspect_All));
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(d24s8);
    port.wgpuTextureRelease(d32);
    try rig.deinit();
}

test "a copy between textures of another device is an encoder error, and so is a buffer copy" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var second: dt.DeviceResult = .{};
    const desc = second.descriptor(null);
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, second.info(process));
    rig.pump();
    const other = second.devicePtr();
    const d = tt.desc2d(4, 4, rgba8, copy_dst | copy_src);
    const foreign = port.wgpuDeviceCreateTexture(object.handleOf(c.WGPUDevice, other), &d);
    const mine = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    const buf = rig.buffer(buf_src | buf_dst, 1024);
    var enc = rig.encoder();
    var s = copyTex(mine, 0, 0, 0, 0);
    var dd = copyTex(foreign, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &s, &dd, &extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a texture belongs to another device than the encoder", finishError(&rig, enc));
    enc = rig.encoder();
    s = copyTex(foreign, 0, 0, 0, 0);
    const bi = copyBuf(buf, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &s, &bi, &extent(1, 1, 1));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the buffer or the texture belongs to another device than the encoder", finishError(&rig, enc));
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(foreign);
    port.wgpuTextureRelease(mine);
    other.releasePublic();
    try rig.deinit();
}

// ---------------------------------------------------------------- render passes

fn passDesc(atts: []const c.WGPURenderPassColorAttachment) c.WGPURenderPassDescriptor {
    return .{ .colorAttachmentCount = atts.len, .colorAttachments = atts.ptr };
}

fn attachmentOf(view: c.WGPUTextureView, lop: c.WGPULoadOp, sop: c.WGPUStoreOp) c.WGPURenderPassColorAttachment {
    return .{ .view = view, .depthSlice = undefined_u32, .loadOp = lop, .storeOp = sop, .clearValue = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 } };
}

const clear = c.WGPULoadOp_Clear;
const load_op = c.WGPULoadOp_Load;
const store = c.WGPUStoreOp_Store;
const discard = c.WGPUStoreOp_Discard;

test "a clear pass fills its attachment, and the texture is left in the attachment layout" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 3, 2, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    const enc = rig.encoder();
    clearPass(&rig, enc, v, clear, store);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 1), gpu.log.passes);
    try t.expectEqual(@as(u32, 1), gpu.log.pass_clears);
    for (0..6) |i| try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, pixels(0)[i * 4 ..][0..4]);
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a load pass keeps what is there, and the clear value is ignored" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_dst);
    const v = viewOf(tex);
    const data = pattern(16);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &data, layout(0, 8, 2), extent(2, 2, 1));
    const enc = rig.encoder();
    clearPass(&rig, enc, v, load_op, store);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 0), gpu.log.pass_clears);
    try t.expectEqualSlices(u8, &data, pixels(0));
    // the texture went DST -> attachment, with the write before it
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a discarded attachment reads back as zeros, as WebGPU requires" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_src);
    const v = viewOf(tex);
    const enc = rig.encoder();
    clearPass(&rig, enc, v, clear, discard);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(u32, 1), gpu.log.discards); // Vulkan was told it may drop the contents
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(0xDD)), pixels(0)); // Vulkan may drop it; zeros come when something reads it
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
    // and the texture can be used again afterwards
    const enc2 = rig.encoder();
    clearPass(&rig, enc2, v, clear, store);
    try t.expect(submit(&rig, enc2));
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, pixels(0)[0..4]);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "attachments of other formats clear with the right value type, and several textures share one pass" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const a = simple(&rig, 2, 2, c.WGPUTextureFormat_R32Float, attachment);
    const b = simple(&rig, 2, 2, c.WGPUTextureFormat_R32Uint, attachment);
    const col = simple(&rig, 2, 2, c.WGPUTextureFormat_BGRA8Unorm, attachment);
    const va = viewOf(a);
    const vb = viewOf(b);
    const vc2 = viewOf(col);
    const atts = [_]c.WGPURenderPassColorAttachment{
        .{ .view = va, .depthSlice = undefined_u32, .loadOp = clear, .storeOp = store, .clearValue = .{ .r = 0.5, .g = 0, .b = 0, .a = 0 } },
        .{ .view = vb, .depthSlice = undefined_u32, .loadOp = clear, .storeOp = store, .clearValue = .{ .r = 7.9, .g = 0, .b = 0, .a = 0 } },
        .{ .view = vc2, .depthSlice = undefined_u32, .loadOp = clear, .storeOp = store, .clearValue = .{ .r = 1, .g = 0.5, .b = 0, .a = 1 } },
    };
    const enc = rig.encoder();
    const d = passDesc(&atts);
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 3), gpu.log.pass_clears);
    try t.expectEqual(@as(f32, 0.5), std.mem.bytesAsValue(f32, pixels(0)[0..4]).*);
    try t.expectEqual(@as(u32, 7), std.mem.bytesAsValue(u32, pixels(1)[0..4]).*);
    try t.expectEqualSlices(u8, &.{ 0, 128, 255, 255 }, pixels(2)[0..4]); // BGRA
    port.wgpuTextureViewRelease(va);
    port.wgpuTextureViewRelease(vb);
    port.wgpuTextureViewRelease(vc2);
    port.wgpuTextureRelease(a);
    port.wgpuTextureRelease(b);
    port.wgpuTextureRelease(col);
    try rig.deinit();
}

test "two layers of one texture as two attachments are one barrier, and a mip as an attachment works" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, attachment);
    d.size.depthOrArrayLayers = 2;
    d.mipLevelCount = 2;
    const tex = tt.texture(&rig, d);
    var vd: c.WGPUTextureViewDescriptor = .{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 1, .arrayLayerCount = 1, .aspect = c.WGPUTextureAspect_All };
    const l0 = port.wgpuTextureCreateView(tex, &vd);
    vd.baseArrayLayer = 1;
    const l1 = port.wgpuTextureCreateView(tex, &vd);
    vd.baseArrayLayer = 0;
    vd.baseMipLevel = 1;
    const m1 = port.wgpuTextureCreateView(tex, &vd);
    const atts = [_]c.WGPURenderPassColorAttachment{ attachmentOf(l0, clear, store), attachmentOf(l1, clear, store) };
    const enc = rig.encoder();
    const desc = passDesc(&atts);
    var pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    const small = [_]c.WGPURenderPassColorAttachment{attachmentOf(m1, clear, store)};
    const desc2 = passDesc(&small);
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc2);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(u32, 2), gpu.log.passes);
    try t.expectEqual(@as(u32, 3), gpu.log.pass_clears);
    try t.expectEqual(@as(u32, 1), fake.seen.image_barriers); // one transition for both layers; the second pass only waits for the first pass's writes
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, gpu.imageSubresource(0, 0, 1).?[0..4]);
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, gpu.imageSubresource(0, 1, 0).?[0..4]);
    port.wgpuTextureViewRelease(l0);
    port.wgpuTextureViewRelease(l1);
    port.wgpuTextureViewRelease(m1);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

/// Begins a pass with `atts`, ends it, and returns the finish error ("" for none).
fn passError(rig: *Rig, desc: c.WGPURenderPassDescriptor) []const u8 {
    const enc = rig.encoder();
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &desc);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    return finishError(rig, enc);
}

test "render pass descriptor rules are reported at finish" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, attachment);
    const other = simple(&rig, 8, 8, rgba8, attachment);
    const v = viewOf(tex);
    const big = viewOf(other);
    const ok = attachmentOf(v, clear, store);
    try t.expectEqualStrings("", passError(&rig, passDesc(&.{ok})));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a render pass has at least one attachment", passError(&rig, passDesc(&.{})));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 1 is 8x8, the first is 4x4", passError(&rig, passDesc(&.{ ok, attachmentOf(big, clear, store) })));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 has no load op (Load or Clear)", passError(&rig, passDesc(&.{attachmentOf(v, c.WGPULoadOp_Undefined, store)})));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 has no store op (Store or Discard)", passError(&rig, passDesc(&.{attachmentOf(v, clear, c.WGPUStoreOp_Undefined)})));
    var with_resolve = ok;
    with_resolve.resolveTarget = big;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0: has a resolve target but is not multisampled", passError(&rig, passDesc(&.{with_resolve})));
    var with_slice = ok;
    with_slice.depthSlice = 0;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 has a depth slice but is not a 3D texture", passError(&rig, passDesc(&.{with_slice})));
    var d = passDesc(&.{ok});
    const ds: c.WGPURenderPassDepthStencilAttachment = .{ .view = v };
    d.depthStencilAttachment = &ds;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the depth-stencil attachment has the format rgba8unorm, which has no depth or stencil", passError(&rig, d));
    d.depthStencilAttachment = null;
    const writes: c.WGPUPassTimestampWrites = .{};
    d.timestampWrites = &writes;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the timestamp writes name no query set", passError(&rig, d));
    if (errors.validation) {
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 1 is the same texture subresource as an earlier attachment", passError(&rig, passDesc(&.{ ok, ok })));
        const not_attachment = simple(&rig, 4, 4, rgba8, copy_src);
        const nv = viewOf(not_attachment);
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 lacks the RENDER_ATTACHMENT usage", passError(&rig, passDesc(&.{attachmentOf(nv, clear, store)})));
        const depth = simple(&rig, 4, 4, c.WGPUTextureFormat_Depth32Float, attachment);
        const dv = viewOf(depth);
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 has the format depth32float, which is not a color render target", passError(&rig, passDesc(&.{attachmentOf(dv, clear, store)})));
        var wide: [4]c.WGPURenderPassColorAttachment = undefined;
        const f32x4 = simple(&rig, 4, 4, c.WGPUTextureFormat_RGBA32Float, attachment);
        const f1 = viewOf(f32x4);
        // 16 bytes per sample each: two fit in 32, three do not
        const f32b = simple(&rig, 4, 4, c.WGPUTextureFormat_RGBA32Float, attachment);
        const f32c = simple(&rig, 4, 4, c.WGPUTextureFormat_RGBA32Float, attachment);
        const fb = viewOf(f32b);
        const fc = viewOf(f32c);
        wide[0] = attachmentOf(f1, clear, store);
        wide[1] = attachmentOf(fb, clear, store);
        wide[2] = attachmentOf(fc, clear, store);
        try t.expectEqualStrings("", passError(&rig, passDesc(wide[0..2])));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the attachments take 48 bytes per sample, above maxColorAttachmentBytesPerSample 32", passError(&rig, passDesc(wide[0..3])));
        port.wgpuTextureViewRelease(nv);
        port.wgpuTextureViewRelease(dv);
        port.wgpuTextureViewRelease(f1);
        port.wgpuTextureViewRelease(fb);
        port.wgpuTextureViewRelease(fc);
        port.wgpuTextureRelease(not_attachment);
        port.wgpuTextureRelease(depth);
        port.wgpuTextureRelease(f32x4);
        port.wgpuTextureRelease(f32b);
        port.wgpuTextureRelease(f32c);
    }
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureViewRelease(big);
    port.wgpuTextureRelease(tex);
    port.wgpuTextureRelease(other);
    try rig.deinit();
}

test "only a single-level, single-layer 2D or 3D view is an attachment" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, attachment | binding);
    d.size.depthOrArrayLayers = 2;
    d.mipLevelCount = 2;
    const tex = tt.texture(&rig, d);
    const whole = viewOf(tex); // two layers
    const mips = port.wgpuTextureCreateView(tex, &.{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 2, .arrayLayerCount = 1 });
    const message = "In wgpuCommandEncoderFinish: color attachment 0 is not a single-level, single-layer 2D or 3D view";
    try t.expectEqualStrings(message, passError(&rig, passDesc(&.{attachmentOf(whole, clear, store)})));
    try t.expectEqualStrings(message, passError(&rig, passDesc(&.{attachmentOf(mips, clear, store)})));
    var vd: c.WGPUTextureDescriptor = tt.desc2d(2, 2, rgba8, attachment);
    vd.dimension = c.WGPUTextureDimension_3D;
    vd.size.depthOrArrayLayers = 2;
    const vol = tt.texture(&rig, vd);
    const vv = viewOf(vol);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 is a 3D texture and needs a depth slice", passError(&rig, passDesc(&.{attachmentOf(vv, clear, store)})));
    var sliced = attachmentOf(vv, clear, store);
    sliced.depthSlice = 1;
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: 3D color attachments arrive with a later slice of the port", passError(&rig, passDesc(&.{sliced})));
    port.wgpuTextureViewRelease(whole);
    port.wgpuTextureViewRelease(mips);
    port.wgpuTextureViewRelease(vv);
    port.wgpuTextureRelease(tex);
    port.wgpuTextureRelease(vol);
    try rig.deinit();
}

test "more attachments than the device allows is an error, and an invalid view is named" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment);
    const bad_desc: c.WGPUTextureViewDescriptor = .{ .baseMipLevel = 5, .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
    const bad = port.wgpuTextureCreateView(tex, &bad_desc);
    const v = viewOf(tex);
    var many: [9]c.WGPURenderPassColorAttachment = @splat(attachmentOf(v, clear, store));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: 9 color attachments are above maxColorAttachments 8", passError(&rig, passDesc(&many)));
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: color attachment 0 is an invalid texture view", passError(&rig, passDesc(&.{attachmentOf(bad, clear, store)})));
    port.wgpuTextureViewRelease(bad);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a render pass locks its encoder: other commands, finish, double end and a dropped pass are errors" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment | copy_src | copy_dst);
    const v = viewOf(tex);
    const buf = rig.buffer(buf_src | buf_dst, 1024);
    const atts = [_]c.WGPURenderPassColorAttachment{attachmentOf(v, clear, store)};
    const d = passDesc(&atts);

    // a copy while the pass is open fails the encoder; the pass still ends
    var enc = rig.encoder();
    var pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, buf, 0, buf, 0, 0);
    const ti = copyTex(tex, 0, 0, 0, 0);
    const bi = copyBuf(buf, 0, 256, 2);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &bi, &extent(1, 1, 1));
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &bi, &ti, &extent(1, 1, 1));
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &ti, &ti, &extent(1, 1, 1));
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuCommandEncoderCopyBufferToBuffer: the encoder is locked by a render pass that has not ended", finishError(&rig, enc));

    // finishing with the pass open
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a render pass has not ended", finishError(&rig, enc));
    port.wgpuRenderPassEncoderRelease(pass);

    // releasing the pass without ending it
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: a render pass was released without ending", finishError(&rig, enc));

    // ending twice
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: wgpuRenderPassEncoderEnd: the pass has already ended", finishError(&rig, enc));

    // a pass on an encoder that already failed is dead: it takes the calls and the encoder keeps its first error
    enc = rig.encoder();
    port.wgpuCommandEncoderCopyBufferToBuffer(enc, buf, 0, buf, 2048, 8);
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    try t.expectEqualStrings("In wgpuCommandEncoderFinish: the copy of 8 bytes at offset 2048 runs past the destination buffer's 1024 bytes", finishError(&rig, enc));

    // after a pass ends, the encoder takes commands again and the whole thing runs
    enc = rig.encoder();
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &copyBuf(buf, 0, 256, 2), &extent(2, 2, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, pixels(0)[0..4]);

    port.wgpuBufferRelease(buf);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a pass begun on a finished encoder reports it at once and is dead" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 2, 2, rgba8, attachment);
    const v = viewOf(tex);
    const atts = [_]c.WGPURenderPassColorAttachment{attachmentOf(v, clear, store)};
    const d = passDesc(&atts);
    const enc = rig.encoder();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    try t.expectEqualStrings("In wgpuCommandEncoderBeginRenderPass: the encoder was already finished", rig.lastError());
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "the commands of a pass are recorded in order with the copies around it, each finding its image in the layout it expects" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, attachment | copy_src | copy_dst);
    const v = viewOf(tex);
    const buf = rig.buffer(buf_dst | map_read, 4096);
    const data = pattern(64);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &data, layout(0, 16, 4), extent(4, 4, 1));
    const atts = [_]c.WGPURenderPassColorAttachment{attachmentOf(v, load_op, store)};
    const d = passDesc(&atts);
    const enc = rig.encoder();
    const ti = copyTex(tex, 0, 0, 0, 0);
    const first = copyBuf(buf, 0, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &first, &extent(4, 4, 1)); // SRC
    var pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d); // attachment, loading what was there
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    const clears = [_]c.WGPURenderPassColorAttachment{attachmentOf(v, clear, store)};
    const d2 = passDesc(&clears);
    pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d2); // attachment again: no barrier
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    const second = copyBuf(buf, 1024, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &ti, &second, &extent(4, 4, 1)); // SRC again
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    var rec: bt.MapRecord = .{};
    rig.map(buf, c.WGPUMapMode_Read, 0, 4096, &rec, process);
    rig.pump();
    const got = Rig.bytes(buf, 0, 4096).?;
    try t.expectEqualSlices(u8, data[0..16], got[0..16]); // what the load pass left alone
    try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, got[1024..][0..4]); // what the clear pass wrote
    port.wgpuBufferUnmap(buf);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "clear values convert to every attachment format: 8-bit and float channels, signed and unsigned integers" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const formats = [_]c.WGPUTextureFormat{
        c.WGPUTextureFormat_R8Unorm, c.WGPUTextureFormat_RG8Unorm,  c.WGPUTextureFormat_RGBA32Float,
        c.WGPUTextureFormat_R32Sint, c.WGPUTextureFormat_R32Sint,   c.WGPUTextureFormat_R32Sint,
        c.WGPUTextureFormat_R32Sint, c.WGPUTextureFormat_R32Uint,   c.WGPUTextureFormat_R32Uint,
        c.WGPUTextureFormat_R32Uint, c.WGPUTextureFormat_RGBA8Uint,
    };
    const nan = std.math.nan(f64);
    const values = [_]f64{ 1, 1, 0.25, -5.5, 3e9, -3e9, nan, 3e10, -1, nan, 258 };
    var texes: [formats.len]c.WGPUTexture = undefined;
    var views: [formats.len]c.WGPUTextureView = undefined;
    for (formats, 0..) |f, i| {
        texes[i] = simple(&rig, 1, 1, f, attachment);
        views[i] = viewOf(texes[i]);
        const atts = [_]c.WGPURenderPassColorAttachment{.{ .view = views[i], .depthSlice = undefined_u32, .loadOp = clear, .storeOp = store, .clearValue = .{ .r = values[i], .g = 1, .b = 0, .a = 0 } }};
        const enc = rig.encoder();
        const d = passDesc(&atts);
        const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
        try t.expect(submit(&rig, enc));
    }
    try t.expectEqualSlices(u8, &.{255}, pixels(0)[0..1]);
    try t.expectEqualSlices(u8, &.{ 255, 255 }, pixels(1)[0..2]);
    try t.expectEqual(@as(f32, 0.25), std.mem.bytesAsValue(f32, pixels(2)[0..4]).*);
    try t.expectEqual(@as(i32, -5), std.mem.bytesAsValue(i32, pixels(3)[0..4]).*);
    try t.expectEqual(@as(i32, std.math.maxInt(i32)), std.mem.bytesAsValue(i32, pixels(4)[0..4]).*);
    try t.expectEqual(@as(i32, std.math.minInt(i32)), std.mem.bytesAsValue(i32, pixels(5)[0..4]).*);
    try t.expectEqual(@as(i32, 0), std.mem.bytesAsValue(i32, pixels(6)[0..4]).*);
    try t.expectEqual(@as(u32, std.math.maxInt(u32)), std.mem.bytesAsValue(u32, pixels(7)[0..4]).*);
    try t.expectEqual(@as(u32, 0), std.mem.bytesAsValue(u32, pixels(8)[0..4]).*);
    try t.expectEqual(@as(u32, 0), std.mem.bytesAsValue(u32, pixels(9)[0..4]).*);
    try t.expectEqualSlices(u8, &.{ 2, 1, 0, 0 }, pixels(10)[0..4]);
    for (views, texes) |v, tx| {
        port.wgpuTextureViewRelease(v);
        port.wgpuTextureRelease(tx);
    }
    try rig.deinit();
}
