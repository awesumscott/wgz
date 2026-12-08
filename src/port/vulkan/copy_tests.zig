//! `writeTexture`, the three texture copies and clear-only render passes, through the exported `wgpu*` functions against
//! `fake_vk.zig`, which keeps real image bytes and layouts: these tests read the texels the GPU would have and the layout every
//! command found its images in. One test per validation rule, then failure sweeps and the inherited fault and race tests.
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

/// Finishes `enc` (released) and returns the finish error, or "" when there was none.
pub fn finishError(rig: *Rig, enc: c.WGPUCommandEncoder) []const u8 {
    const before = rig.errorCount();
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandBufferRelease(cb);
    port.wgpuCommandEncoderRelease(enc);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

pub fn layoutIs(index: usize, wanted: c_uint) !void {
    try t.expectEqual(@as(vc.VkImageLayout, wanted), fake.imageLayout(index));
}

// ---------------------------------------------------------------- writeTexture

test "writeTexture repacks rows tightly through staging and the next submission carries it" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 3, 2, rgba8, copy_dst | copy_src);
    const data = pattern(40);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &data, layout(4, 20, undefined_u32), tt.extent(3, 2, 1));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    try t.expectEqual(@as(i32, 1), fake.seen.live_buffers); // the staging buffer
    try t.expectEqual(@as(u32, 0), fake.seen.submits);
    poll(&rig);
    try t.expectEqual(@as(u32, 1), fake.seen.submits);
    try t.expectEqual(@as(u32, 1), fake.seen.last_submit_cmds);
    try t.expectEqual(@as(u32, 1), gpu.log.image_copies);
    try t.expectEqualSlices(u8, data[4..16], pixels(0)[0..12]);
    try t.expectEqualSlices(u8, data[24..36], pixels(0)[12..24]);
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
    try t.expectEqual(@as(i32, 0), fake.seen.live_buffers); // freed when the submission retired
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "writeTexture takes any bytesPerRow, an undefined stride for one row, and writes a region of a mip and layer" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(4, 4, rgba8, copy_dst);
    d.size.depthOrArrayLayers = 2;
    d.mipLevelCount = 2;
    const tex = tt.texture(&rig, d);
    const data = pattern(64);
    // layer 1, mip 1 (2x2), origin (1, 0): one texel wide, two rows, rows 7 bytes apart (not even a texel multiple)
    writeTex(&rig, copyTex(tex, 1, 1, 0, 1), &data, layout(0, 7, undefined_u32), extent(1, 2, 1));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // one row needs no stride at all
    writeTex(&rig, copyTex(tex, 0, 0, 3, 0), &data, layout(8, undefined_u32, undefined_u32), extent(4, 1, 1));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    poll(&rig);
    const mip1 = gpu.imageSubresource(0, 1, 1).?;
    try t.expectEqualSlices(u8, data[0..4], mip1[4..8]);
    try t.expectEqualSlices(u8, data[7..11], mip1[12..16]);
    try t.expectEqual(@as(u8, 0), mip1[0]);
    try t.expectEqualSlices(u8, data[8..24], gpu.imageSubresource(0, 0, 0).?[48..64]);
    try t.expectEqual(@as(u8, 0xAA), gpu.imageSubresource(0, 0, 1).?[0]); // the other layer is untouched, and not cleared either
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "writeTexture to a 3D texture writes depth slices with the data's own image stride" {
    var rig: Rig = undefined;
    try rig.init(.{});
    var d = tt.desc2d(2, 2, c.WGPUTextureFormat_R8Unorm, copy_dst);
    d.dimension = c.WGPUTextureDimension_3D;
    d.size.depthOrArrayLayers = 3;
    const tex = tt.texture(&rig, d);
    const data = pattern(40);
    // two slices (1 and 2), rows 3 bytes apart, images 4 rows (12 bytes) apart
    writeTex(&rig, copyTex(tex, 0, 0, 0, 1), &data, layout(0, 3, 4), extent(2, 2, 2));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    poll(&rig);
    const vol = gpu.imageSubresource(0, 0, 0).?;
    try t.expectEqualSlices(u8, &.{ 0, 0, 0, 0 }, vol[0..4]);
    try t.expectEqualSlices(u8, data[0..2], vol[4..6]);
    try t.expectEqualSlices(u8, data[3..5], vol[6..8]);
    try t.expectEqualSlices(u8, data[12..14], vol[8..10]);
    try t.expectEqualSlices(u8, data[15..17], vol[10..12]);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "an empty writeTexture is valid and records nothing" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    writeTex(&rig, copyTex(tex, 0, 0, 0, 0), &pattern(64), layout(0, 16, 4), extent(0, 4, 1)); // the rows still need their strides, so data
    writeTex(&rig, copyTex(tex, 0, 4, 4, 0), "", layout(0, undefined_u32, undefined_u32), extent(0, 0, 0));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    poll(&rig);
    try t.expectEqual(@as(u32, 0), gpu.log.image_copies);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

/// Writes `extent` at `origin` of mip `mip` with `data_len` bytes laid out as `l` and returns the error ("" for none).
pub fn writeError(rig: *Rig, tex: c.WGPUTexture, mip: u32, org: [3]u32, aspect: c.WGPUTextureAspect, data_len: usize, l: c.WGPUTexelCopyBufferLayout, e: c.WGPUExtent3D) []const u8 {
    var data: [1024]u8 = @splat(7);
    var dst = copyTex(tex, mip, org[0], org[1], org[2]);
    dst.aspect = aspect;
    const before = rig.errorCount();
    port.wgpuQueueWriteTexture(rig.queue, &dst, &data, data_len, &l, &e);
    return if (rig.errorCount() == before) "" else rig.lastError();
}

test "writeTexture rules" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst);
    const ok = layout(0, 16, 4);
    const all = c.WGPUTextureAspect_All;
    // bounds and sizes are checked in every build
    try t.expectEqualStrings("In wgpuQueueWriteTexture: mip level 1 is not one of the texture's 1", writeError(&rig, tex, 1, .{ 0, 0, 0 }, all, 64, ok, extent(1, 1, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the copy of 4x4x1 at (1,0,0) is outside the mip level's 4x4x1", writeError(&rig, tex, 0, .{ 1, 0, 0 }, all, 64, ok, extent(4, 4, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the copy of 1x1x2 at (0,0,0) is outside the mip level's 4x4x1", writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 64, ok, extent(1, 1, 2)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the copy needs 64 bytes at offset 0 but there are 63", writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 63, ok, extent(4, 4, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: bytesPerRow is needed to copy more than one row", writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 64, layout(0, undefined_u32, undefined_u32), extent(4, 2, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: bytesPerRow 8 is smaller than a row of the copy (16 bytes)", writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 64, layout(0, 8, 4), extent(4, 2, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the texture's format has no such aspect", writeError(&rig, tex, 0, .{ 0, 0, 0 }, c.WGPUTextureAspect_DepthOnly, 64, ok, extent(4, 4, 1)));
    try t.expectEqualStrings("", writeError(&rig, tex, 0, .{ 0, 0, 0 }, all, 64, ok, extent(4, 4, 1)));
    try t.expectEqualStrings("", writeError(&rig, tex, 0, .{ 0, 0, 0 }, c.WGPUTextureAspect_Undefined, 16, layout(0, 16, 4), extent(4, 1, 1)));
    if (errors.validation) {
        const no_dst = simple(&rig, 4, 4, rgba8, copy_src);
        try t.expectEqualStrings("In wgpuQueueWriteTexture: the texture lacks the COPY_DST usage", writeError(&rig, no_dst, 0, .{ 0, 0, 0 }, all, 64, ok, extent(1, 1, 1)));
        port.wgpuTextureRelease(no_dst);
    }
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "writeTexture to a depth-stencil texture takes one copyable aspect at a time" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const d16 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth16Unorm, copy_dst);
    const d32 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth32Float, copy_dst);
    const d24s8 = simple(&rig, 2, 2, c.WGPUTextureFormat_Depth24PlusStencil8, copy_dst);
    const depth = c.WGPUTextureAspect_DepthOnly;
    const stencil = c.WGPUTextureAspect_StencilOnly;
    try t.expectEqualStrings("", writeError(&rig, d16, 0, .{ 0, 0, 0 }, depth, 8, layout(0, 4, 2), extent(2, 2, 1)));
    try t.expectEqualStrings("", writeError(&rig, d24s8, 0, .{ 0, 0, 0 }, stencil, 4, layout(0, 2, 2), extent(2, 2, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the format depth32float cannot be written this way (a depth-stencil format is written one aspect at a time, and not every aspect can be)", writeError(&rig, d32, 0, .{ 0, 0, 0 }, depth, 16, layout(0, 8, 2), extent(2, 2, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the format depth24plus-stencil8 cannot be written this way (a depth-stencil format is written one aspect at a time, and not every aspect can be)", writeError(&rig, d24s8, 0, .{ 0, 0, 0 }, depth, 16, layout(0, 8, 2), extent(2, 2, 1)));
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the format depth24plus-stencil8 cannot be written this way (a depth-stencil format is written one aspect at a time, and not every aspect can be)", writeError(&rig, d24s8, 0, .{ 0, 0, 0 }, c.WGPUTextureAspect_All, 16, layout(0, 8, 2), extent(2, 2, 1)));
    poll(&rig);
    // the D24S8 stencil plane is the fourth byte of each texel
    const texels = pixels(2);
    try t.expectEqual(@as(u8, 7), texels[3]);
    try t.expectEqual(@as(u8, 0xAA), texels[0]); // the depth plane is nobody's business
    port.wgpuTextureRelease(d16);
    port.wgpuTextureRelease(d32);
    port.wgpuTextureRelease(d24s8);
    try rig.deinit();
}

test "writeTexture to a texture of another device is an error" {
    if (!errors.validation) return error.SkipZigTest;
    var rig: Rig = undefined;
    try rig.init(.{});
    var second: dt.DeviceResult = .{};
    const desc = second.descriptor(null);
    _ = port.wgpuAdapterRequestDevice(rig.adapter, &desc, second.info(process));
    rig.pump();
    const other = second.devicePtr();
    const d = tt.desc2d(4, 4, rgba8, copy_dst);
    const foreign = port.wgpuDeviceCreateTexture(object.handleOf(c.WGPUDevice, other), &d);
    try t.expectEqualStrings("In wgpuQueueWriteTexture: the texture belongs to another device", writeError(&rig, foreign, 0, .{ 0, 0, 0 }, c.WGPUTextureAspect_All, 64, layout(0, 16, 4), extent(1, 1, 1)));
    port.wgpuTextureRelease(foreign);
    other.releasePublic();
    try rig.deinit();
}

// ---------------------------------------------------------------- buffer <-> texture copies

test "buffer to texture and texture to buffer move the texels, with a barrier for every layout change" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 8, 4, rgba8, copy_dst | copy_src);
    const src = rig.buffer(buf_src | buf_dst, 2048);
    const out = rig.buffer(buf_dst | map_read, 2048);
    // 3x2 texels per row, rows 256 bytes apart, starting at a texel-aligned offset
    var data: [768]u8 = @splat(0);
    for (0..2) |y| for (0..12) |x| {
        data[256 + y * 256 + x] = @intCast(y * 100 + x + 1);
    };
    rig.write(src, 0, &data);

    const enc = rig.encoder();
    const to_tex_src = copyBuf(src, 256, 256, 2);
    const to_tex_dst = copyTex(tex, 0, 2, 1, 0);
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &to_tex_src, &to_tex_dst, &extent(3, 2, 1));
    const from_tex_src = copyTex(tex, 0, 0, 0, 0);
    const from_tex_dst = copyBuf(out, 512, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &from_tex_src, &from_tex_dst, &extent(8, 4, 1));
    try t.expect(submit(&rig, enc));
    try t.expectEqual(@as(usize, 0), rig.errorCount());
    // zero-init (clear), buffer write, copy into the texture, copy out: the texture went DST (clear and copy) then SRC
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
    try t.expectEqual(@as(u32, 2), gpu.log.image_copies);
    try t.expectEqual(@as(u32, 2), fake.seen.image_barriers); // UNDEFINED to DST at creation; DST to SRC before the read
    var rec: bt.MapRecord = .{};
    rig.map(out, c.WGPUMapMode_Read, 0, 2048, &rec, process);
    rig.pump();
    const got = Rig.bytes(out, 0, 2048).?;
    // row y of the texture sits at 512 + y * 256; the written block is at x 2..5, y 1..3
    try t.expectEqualSlices(u8, data[256..268], got[512 + 256 + 8 ..][0..12]);
    try t.expectEqualSlices(u8, data[512..524], got[512 + 512 + 8 ..][0..12]);
    try t.expectEqual(@as(u8, 0), got[512]); // untouched texels are still zero
    try t.expectEqual(@as(u8, 0), got[512 + 256 + 7]);
    port.wgpuBufferUnmap(out);
    port.wgpuBufferRelease(src);
    port.wgpuBufferRelease(out);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

test "a texture copied twice in a row needs no second barrier, and a write after a read does" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    const buf = rig.buffer(buf_src | buf_dst, 4096);
    const enc = rig.encoder();
    const b = copyBuf(buf, 0, 256, 4);
    const a = copyTex(tex, 0, 0, 0, 0);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &a, &b, &extent(4, 4, 1));
    const b2 = copyBuf(buf, 1024, 256, 4);
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &a, &b2, &extent(4, 4, 1));
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &b, &a, &extent(4, 4, 1));
    try t.expect(submit(&rig, enc));
    // creation (UNDEFINED to DST), the first read (DST to SRC), the write (SRC to DST); the second read shares the first's barrier
    try t.expectEqual(@as(u32, 3), fake.seen.image_barriers);
    const read_wait = fake.imageBarrier(1); // the lazy clear's write must be visible to the read
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL), read_wait.new);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), read_wait.src_access);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_READ_BIT), read_wait.dst_access);
    const write_wait = fake.imageBarrier(2); // the write waits for the reads and the earlier write
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL), write_wait.old);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), write_wait.src_access);
    try t.expect(write_wait.src_stage & vc.VK_PIPELINE_STAGE_2_ALL_TRANSFER_BIT != 0);
    try t.expectEqual(@as(u64, vc.VK_ACCESS_2_TRANSFER_WRITE_BIT), write_wait.dst_access);
    try layoutIs(0, vc.VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}

/// Records a buffer-to-texture copy (or, with `to_buffer`, the reverse) and returns the finish error, "" for none.
pub fn bufferCopyError(rig: *Rig, to_buffer: bool, buf: c.WGPUBuffer, bl: c.WGPUTexelCopyBufferInfo, tex: c.WGPUTexture, mip: u32, org: [3]u32, aspect: c.WGPUTextureAspect, e: c.WGPUExtent3D) []const u8 {
    _ = buf;
    const enc = rig.encoder();
    var texinfo = copyTex(tex, mip, org[0], org[1], org[2]);
    texinfo.aspect = aspect;
    if (to_buffer) port.wgpuCommandEncoderCopyTextureToBuffer(enc, &texinfo, &bl, &e) else port.wgpuCommandEncoderCopyBufferToTexture(enc, &bl, &texinfo, &e);
    return finishError(rig, enc);
}

test "buffer-texture copy rules are reported at finish" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = simple(&rig, 4, 4, rgba8, copy_dst | copy_src);
    const buf = rig.buffer(buf_src | buf_dst, 1024);
    const all = c.WGPUTextureAspect_All;
    const Case = struct { to_buffer: bool, layout: c.WGPUTexelCopyBufferInfo, mip: u32 = 0, org: [3]u32 = .{ 0, 0, 0 }, aspect: c.WGPUTextureAspect = all, e: c.WGPUExtent3D, message: []const u8 };
    const always = [_]Case{
        .{ .to_buffer = false, .layout = copyBuf(buf, 0, 256, 4), .mip = 2, .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: mip level 2 is not one of the texture's 1" },
        .{ .to_buffer = false, .layout = copyBuf(buf, 0, 256, 4), .org = .{ 2, 0, 0 }, .e = extent(4, 1, 1), .message = "In wgpuCommandEncoderFinish: the copy of 4x1x1 at (2,0,0) is outside the mip level's 4x4x1" },
        .{ .to_buffer = true, .layout = copyBuf(buf, 0, 256, 4), .e = extent(4, 4, 2), .message = "In wgpuCommandEncoderFinish: the copy of 4x4x2 at (0,0,0) is outside the mip level's 4x4x1" },
        .{ .to_buffer = true, .layout = copyBuf(buf, 0, 256, 4), .aspect = c.WGPUTextureAspect_StencilOnly, .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: the texture's format has no such aspect" },
        .{ .to_buffer = false, .layout = copyBuf(buf, 512, 256, 4), .e = extent(4, 4, 1), .message = "In wgpuCommandEncoderFinish: the copy needs 784 bytes at offset 512 but there are 1024" },
        .{ .to_buffer = true, .layout = copyBuf(buf, 0, undefined_u32, undefined_u32), .e = extent(4, 2, 1), .message = "In wgpuCommandEncoderFinish: bytesPerRow is needed to copy more than one row" },
        .{ .to_buffer = true, .layout = copyBuf(buf, 2000, 256, 4), .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: the copy needs 4 bytes at offset 2000 but there are 1024" },
    };
    for (always) |cs| {
        try t.expectEqualStrings(cs.message, bufferCopyError(&rig, cs.to_buffer, buf, cs.layout, tex, cs.mip, cs.org, cs.aspect, cs.e));
    }
    if (errors.validation) {
        const rules = [_]Case{
            .{ .to_buffer = false, .layout = copyBuf(buf, 0, 8, 4), .e = extent(4, 1, 1), .message = "In wgpuCommandEncoderFinish: bytesPerRow 8 is smaller than a row of the copy (16 bytes)" },
            .{ .to_buffer = false, .layout = copyBuf(buf, 0, 260, 4), .e = extent(4, 2, 1), .message = "In wgpuCommandEncoderFinish: bytesPerRow 260 is not a multiple of 256" },
            .{ .to_buffer = true, .layout = copyBuf(buf, 2, 256, 4), .e = extent(1, 1, 1), .message = "In wgpuCommandEncoderFinish: the buffer offset 2 is not a multiple of 4" },
        };
        for (rules) |cs| {
            try t.expectEqualStrings(cs.message, bufferCopyError(&rig, cs.to_buffer, buf, cs.layout, tex, cs.mip, cs.org, cs.aspect, cs.e));
        }
        const dst_only = rig.buffer(buf_dst, 1024);
        const src_only = rig.buffer(buf_src, 1024);
        const dst_tex = simple(&rig, 4, 4, rgba8, copy_dst);
        const src_tex = simple(&rig, 4, 4, rgba8, copy_src);
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the buffer lacks the COPY_SRC usage", bufferCopyError(&rig, false, dst_only, copyBuf(dst_only, 0, 256, 4), tex, 0, .{ 0, 0, 0 }, all, extent(1, 1, 1)));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the buffer lacks the COPY_DST usage", bufferCopyError(&rig, true, src_only, copyBuf(src_only, 0, 256, 4), tex, 0, .{ 0, 0, 0 }, all, extent(1, 1, 1)));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the texture lacks the COPY_DST usage", bufferCopyError(&rig, false, buf, copyBuf(buf, 0, 256, 4), src_tex, 0, .{ 0, 0, 0 }, all, extent(1, 1, 1)));
        try t.expectEqualStrings("In wgpuCommandEncoderFinish: the texture lacks the COPY_SRC usage", bufferCopyError(&rig, true, buf, copyBuf(buf, 0, 256, 4), dst_tex, 0, .{ 0, 0, 0 }, all, extent(1, 1, 1)));
        port.wgpuBufferRelease(dst_only);
        port.wgpuBufferRelease(src_only);
        port.wgpuTextureRelease(dst_tex);
        port.wgpuTextureRelease(src_tex);
    }
    // an empty copy is valid, and so is a copy of a single texel at the far corner
    try t.expectEqualStrings("", bufferCopyError(&rig, false, buf, copyBuf(buf, 0, 256, 4), tex, 0, .{ 4, 4, 0 }, all, extent(0, 0, 0)));
    try t.expectEqualStrings("", bufferCopyError(&rig, false, buf, copyBuf(buf, 0, 256, 4), tex, 0, .{ 3, 3, 0 }, all, extent(1, 1, 1)));
    port.wgpuBufferRelease(buf);
    port.wgpuTextureRelease(tex);
    try rig.deinit();
}
