//! Textures, views, `writeTexture`, the four copies, depth and stencil planes and zero-initialisation on the D3D12 backend, through
//! the exported `wgpu*` functions. The scenarios that move texels run on `fake_d3d12.zig` and, on Windows, on the system's D3D12 on
//! the GPU and on WARP with the debug layer on; the fake also checks every footprint's alignment, the state of each subresource
//! every command finds, the heaps textures are placed in, and that nothing in use is released. The core's texture and copy rules
//! are the core's, tested once (`texture_tests.zig`, `copy_tests.zig`); the failure sweeps of `texture_fault_tests.zig` run here
//! over the D3D12 calls.
const std = @import("std");
const c = @import("c");
const fault = @import("fault");
const d3d = @import("../d3d12.zig");
const object = @import("../object.zig");
const port = @import("../port.zig");
const instance_mod = @import("../instance.zig");
const texture_mod = @import("../texture.zig");
const dt = @import("../vulkan/driver_tests.zig");
const core_bt = @import("../vulkan/buffer_tests.zig");
const gpu = @import("../fake/gpu.zig");
const fake = @import("fake_d3d12.zig");
const bt = @import("buffer_tests.zig");
const d3d_buffer = @import("buffer.zig");

const t = std.testing;
const dc = d3d.c;
const Rig = bt.Rig;
const pattern = bt.pattern;
const process = c.WGPUCallbackMode_AllowProcessEvents;

const map_read = c.WGPUBufferUsage_MapRead;
const map_write = c.WGPUBufferUsage_MapWrite;
const buf_src = c.WGPUBufferUsage_CopySrc;
const buf_dst = c.WGPUBufferUsage_CopyDst;
const copy_src = c.WGPUTextureUsage_CopySrc;
const copy_dst = c.WGPUTextureUsage_CopyDst;
const binding = c.WGPUTextureUsage_TextureBinding;
const attachment = c.WGPUTextureUsage_RenderAttachment;
const rgba8 = c.WGPUTextureFormat_RGBA8Unorm;
const all = c.WGPUTextureAspect_All;
const undefined_u32: u32 = std.math.maxInt(u32);

// ---------------------------------------------------------------- helpers

const Shape = struct {
    dimension: c.WGPUTextureDimension = c.WGPUTextureDimension_2D,
    width: u32,
    height: u32 = 1,
    depth: u32 = 1,
    mips: u32 = 1,
    samples: u32 = 1,
    format: c.WGPUTextureFormat = rgba8,
    usage: u64 = copy_src | copy_dst,
};

fn texture(rig: *Rig, s: Shape) c.WGPUTexture {
    const d: c.WGPUTextureDescriptor = .{ .usage = s.usage, .dimension = s.dimension, .size = .{ .width = s.width, .height = s.height, .depthOrArrayLayers = s.depth }, .format = s.format, .mipLevelCount = s.mips, .sampleCount = s.samples };
    return port.wgpuDeviceCreateTexture(rig.dev, &d);
}

fn at(tex: c.WGPUTexture, mip: u32, x: u32, y: u32, z: u32, aspect: c.WGPUTextureAspect) c.WGPUTexelCopyTextureInfo {
    return .{ .texture = tex, .mipLevel = mip, .origin = .{ .x = x, .y = y, .z = z }, .aspect = aspect };
}

fn size(w: u32, h: u32, d: u32) c.WGPUExtent3D {
    return .{ .width = w, .height = h, .depthOrArrayLayers = d };
}

/// Finishes `enc`, submits it and releases both.
fn submit(rig: *Rig, enc: c.WGPUCommandEncoder) void {
    const cb = port.wgpuCommandEncoderFinish(enc, null);
    port.wgpuCommandEncoderRelease(enc);
    port.wgpuQueueSubmit(rig.queue, 1, &[_]c.WGPUCommandBuffer{cb});
    port.wgpuCommandBufferRelease(cb);
}

/// Writes `data` to `dst` with rows of `bytes_per_row` and images of `rows` rows.
fn write(rig: *Rig, dst: c.WGPUTexelCopyTextureInfo, data: []const u8, bytes_per_row: u32, rows: u32, e: c.WGPUExtent3D) void {
    const l: c.WGPUTexelCopyBufferLayout = .{ .offset = 0, .bytesPerRow = bytes_per_row, .rowsPerImage = rows };
    port.wgpuQueueWriteTexture(rig.queue, &dst, data.ptr, data.len, &l, &e);
}

/// The texels `src` has in a box of `e` (`texel` bytes each), copied out through a readback buffer at `offset` and packed tightly
/// into `out`, which it returns.
fn readAt(rig: *Rig, src: c.WGPUTexelCopyTextureInfo, e: c.WGPUExtent3D, texel: u32, offset: u64, out: []u8) ![]u8 {
    const pitch = std.mem.alignForward(u32, e.width * texel, 256);
    const len = offset + @as(u64, pitch) * e.height * e.depthOrArrayLayers;
    const rb = rig.buffer(map_read | buf_dst, len);
    defer port.wgpuBufferRelease(rb);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const dst: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = offset, .bytesPerRow = pitch, .rowsPerImage = e.height }, .buffer = rb };
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &src, &dst, &e);
    submit(rig, enc);
    const bytes = try rig.read(rb, 0, @intCast(len));
    const row = e.width * texel;
    var i: usize = 0;
    while (i < e.height * e.depthOrArrayLayers) : (i += 1) @memcpy(out[i * row ..][0..row], bytes[@intCast(offset + i * pitch)..][0..row]);
    port.wgpuBufferUnmap(rb);
    return out[0 .. row * e.height * e.depthOrArrayLayers];
}

fn read(rig: *Rig, src: c.WGPUTexelCopyTextureInfo, e: c.WGPUExtent3D, texel: u32, out: []u8) ![]u8 {
    return readAt(rig, src, e, texel, 0, out);
}

/// A clear-only render pass over `view`, storing or discarding.
fn clearPass(rig: *Rig, view: c.WGPUTextureView, store: c.WGPUStoreOp) void {
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const att: c.WGPURenderPassColorAttachment = .{ .view = view, .depthSlice = undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = store, .clearValue = .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 } };
    const d: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &d);
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    submit(rig, enc);
}

// ---------------------------------------------------------------- scenarios on every device

/// `writeTexture` with rows that are not 256 bytes apart lands in a region of one mip and layer; the rest of the subresource reads
/// zeros, and the texels come back through a copy to a buffer.
fn writeAndRead(rig: *Rig) !void {
    const tex = texture(rig, .{ .width = 12, .height = 8, .depth = 3, .mips = 2 });
    defer port.wgpuTextureRelease(tex);
    const data = pattern(5 * 4 * 3, 7);
    write(rig, at(tex, 1, 1, 1, 2, all), &data, 20, 3, size(5, 3, 1));
    var buf: [6 * 4 * 4]u8 = undefined;
    const got = try read(rig, at(tex, 1, 0, 0, 2, all), size(6, 4, 1), 4, &buf);
    var want: [6 * 4 * 4]u8 = @splat(0);
    for (0..3) |y| @memcpy(want[((y + 1) * 6 + 1) * 4 ..][0..20], data[y * 20 ..][0..20]);
    try t.expectEqualSlices(u8, &want, got);
    // A one-byte texel, a lone row of an odd width, and a 3D texture's slices.
    const r8 = texture(rig, .{ .width = 7, .format = c.WGPUTextureFormat_R8Unorm });
    defer port.wgpuTextureRelease(r8);
    const row = pattern(7, 1);
    write(rig, at(r8, 0, 0, 0, 0, all), &row, undefined_u32, undefined_u32, size(7, 1, 1));
    var line: [7]u8 = undefined;
    try t.expectEqualSlices(u8, &row, try read(rig, at(r8, 0, 0, 0, 0, all), size(7, 1, 1), 1, &line));
    const vol = texture(rig, .{ .dimension = c.WGPUTextureDimension_3D, .width = 4, .height = 2, .depth = 3 });
    defer port.wgpuTextureRelease(vol);
    const slices = pattern(4 * 4 * 2 * 2, 3);
    write(rig, at(vol, 0, 0, 0, 1, all), &slices, 16, 2, size(4, 2, 2));
    var deep: [4 * 4 * 2 * 3]u8 = undefined;
    const back = try read(rig, at(vol, 0, 0, 0, 0, all), size(4, 2, 3), 4, &deep);
    try t.expect(std.mem.allEqual(u8, back[0..32], 0));
    try t.expectEqualSlices(u8, &slices, back[32..]);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// Copies between a buffer and a texture at offsets that are not 512-aligned, rows of 256 bytes: inside a row, whole rows in, and
/// a row that straddles two footprint rows, each way.
fn unalignedOffsets(rig: *Rig) !void {
    const tex = texture(rig, .{ .width = 64, .height = 4 });
    defer port.wgpuTextureRelease(tex);
    const data = pattern(4096, 11);
    const src = rig.filled(buf_src, &data);
    defer port.wgpuBufferRelease(src);
    // Each band of rows comes from another offset: 4 (inside a row), 768 (three rows in), 500 (a row and 244 bytes: straddles).
    const Band = struct { offset: u64, y: u32 };
    const bands = [_]Band{ .{ .offset = 4, .y = 0 }, .{ .offset = 768, .y = 1 }, .{ .offset = 500, .y = 2 } };
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    for (bands) |b| {
        const from: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = b.offset, .bytesPerRow = 256, .rowsPerImage = 1 }, .buffer = src };
        port.wgpuCommandEncoderCopyBufferToTexture(enc, &from, &at(tex, 0, 0, b.y, 0, all), &size(64, 1, 1));
    }
    // And two rows at once from a straddling offset, into rows 3 and up: only one fits, so one row.
    const two: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = 1020, .bytesPerRow = 256, .rowsPerImage = 1 }, .buffer = src };
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &two, &at(tex, 0, 0, 3, 0, all), &size(64, 1, 1));
    submit(rig, enc);
    var want: [64 * 4 * 4]u8 = undefined;
    for (bands) |b| @memcpy(want[b.y * 256 ..][0..256], data[@intCast(b.offset)..][0..256]);
    @memcpy(want[3 * 256 ..][0..256], data[1020..][0..256]);
    // Read back at a straddling offset too.
    var out: [64 * 4 * 4]u8 = undefined;
    try t.expectEqualSlices(u8, &want, try readAt(rig, at(tex, 0, 0, 0, 0, all), size(64, 4, 1), 4, 260, &out));
    try t.expectEqualSlices(u8, &want, try readAt(rig, at(tex, 0, 0, 0, 0, all), size(64, 4, 1), 4, 4, &out));
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// Texture-to-texture copies: a region into another texture's mip and layer, between layers of one texture (its subresources in
/// two states at once), and between a 3D texture's slices.
fn textureCopies(rig: *Rig) !void {
    const a = texture(rig, .{ .width = 8, .height = 8, .depth = 2 });
    defer port.wgpuTextureRelease(a);
    const b = texture(rig, .{ .width = 16, .height = 16, .depth = 2, .mips = 2 });
    defer port.wgpuTextureRelease(b);
    const data = pattern(8 * 8 * 4, 5);
    write(rig, at(a, 0, 0, 0, 0, all), &data, 32, 8, size(8, 8, 1));
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(a, 0, 2, 2, 0, all), &at(b, 1, 1, 0, 1, all), &size(4, 3, 1));
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(a, 0, 0, 0, 0, all), &at(a, 0, 0, 0, 1, all), &size(8, 8, 1));
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(a, 0, 0, 0, 1, all), &at(a, 0, 0, 0, 0, all), &size(8, 4, 1));
    submit(rig, enc);
    var buf: [8 * 8 * 4]u8 = undefined;
    try t.expectEqualSlices(u8, &data, try read(rig, at(a, 0, 0, 0, 1, all), size(8, 8, 1), 4, &buf));
    try t.expectEqualSlices(u8, &data, try read(rig, at(a, 0, 0, 0, 0, all), size(8, 8, 1), 4, &buf));
    var want: [8 * 8 * 4]u8 = @splat(0);
    for (0..3) |y| @memcpy(want[(y * 8 + 1) * 4 ..][0..16], data[((y + 2) * 8 + 2) * 4 ..][0..16]);
    try t.expectEqualSlices(u8, &want, try read(rig, at(b, 1, 0, 0, 1, all), size(8, 8, 1), 4, &buf));
    const vol = texture(rig, .{ .dimension = c.WGPUTextureDimension_3D, .width = 4, .height = 4, .depth = 4, .mips = 2 });
    defer port.wgpuTextureRelease(vol);
    const slab = pattern(4 * 4 * 4 * 2, 9);
    write(rig, at(vol, 0, 0, 0, 0, all), &slab, 16, 4, size(4, 4, 2));
    const enc2 = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    port.wgpuCommandEncoderCopyTextureToTexture(enc2, &at(vol, 0, 0, 0, 0, all), &at(vol, 1, 0, 0, 0, all), &size(2, 2, 2));
    submit(rig, enc2);
    var small: [2 * 2 * 4 * 2]u8 = undefined;
    const got = try read(rig, at(vol, 1, 0, 0, 0, all), size(2, 2, 2), 4, &small);
    for (0..2) |z| for (0..2) |y| try t.expectEqualSlices(u8, slab[(z * 16 + y * 4) * 4 ..][0..8], got[(z * 4 + y * 2) * 4 ..][0..8]);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// A texture nobody wrote reads zeros, however it is zero-filled: a colour one by a copy from zeros, a render target by a clear, a
/// depth one by a depth-stencil clear (its depth, and the stencil of a combined format), a 1D and a 3D one.
fn zeroInit(rig: *Rig) !void {
    var buf: [64 * 64 * 4]u8 = undefined;
    const Case = struct { shape: Shape, aspect: c.WGPUTextureAspect = all, texel: u32 = 4 };
    const cases = [_]Case{
        .{ .shape = .{ .width = 300, .height = 5 } },
        .{ .shape = .{ .width = 16, .height = 16, .depth = 2, .usage = copy_src | attachment } },
        .{ .shape = .{ .width = 8, .height = 8, .format = c.WGPUTextureFormat_Depth32Float, .usage = copy_src | attachment }, .aspect = c.WGPUTextureAspect_DepthOnly },
        .{ .shape = .{ .width = 8, .height = 8, .format = c.WGPUTextureFormat_Depth24PlusStencil8, .usage = copy_src | binding }, .aspect = c.WGPUTextureAspect_StencilOnly, .texel = 1 },
        .{ .shape = .{ .width = 8, .height = 8, .format = c.WGPUTextureFormat_Depth16Unorm }, .texel = 2 },
        .{ .shape = .{ .dimension = c.WGPUTextureDimension_1D, .width = 33 } },
        .{ .shape = .{ .dimension = c.WGPUTextureDimension_3D, .width = 8, .height = 4, .depth = 3, .usage = copy_src | attachment } },
    };
    for (cases) |cs| {
        const tex = texture(rig, cs.shape);
        defer port.wgpuTextureRelease(tex);
        const depth: u32 = if (cs.shape.dimension == c.WGPUTextureDimension_3D) cs.shape.depth else 1;
        const layer: u32 = if (cs.shape.dimension == c.WGPUTextureDimension_2D) cs.shape.depth - 1 else 0;
        const got = try read(rig, at(tex, 0, 0, 0, layer, cs.aspect), size(cs.shape.width, cs.shape.height, depth), cs.texel, &buf);
        try t.expect(std.mem.allEqual(u8, got, 0));
    }
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// The stencil plane of `depth24plus-stencil8` and of `stencil8` and a `depth16unorm` texture take writes and give them back, and a
/// stencil write leaves the depth plane alone.
fn depthStencil(rig: *Rig) !void {
    var buf: [16 * 16 * 2]u8 = undefined;
    const stencil = pattern(16 * 16, 3);
    for ([_]c.WGPUTextureFormat{ c.WGPUTextureFormat_Depth24PlusStencil8, c.WGPUTextureFormat_Stencil8 }) |f| {
        const tex = texture(rig, .{ .width = 16, .height = 16, .format = f });
        defer port.wgpuTextureRelease(tex);
        write(rig, at(tex, 0, 0, 0, 0, c.WGPUTextureAspect_StencilOnly), &stencil, 16, 16, size(16, 16, 1));
        try t.expectEqualSlices(u8, &stencil, try read(rig, at(tex, 0, 0, 0, 0, c.WGPUTextureAspect_StencilOnly), size(16, 16, 1), 1, &buf));
        // Out to an offset off the footprint's 512-byte placement.
        try t.expectEqualSlices(u8, &stencil, try readAt(rig, at(tex, 0, 0, 0, 0, c.WGPUTextureAspect_StencilOnly), size(16, 16, 1), 1, 260, &buf));
    }
    const d16 = texture(rig, .{ .width = 16, .height = 16, .format = c.WGPUTextureFormat_Depth16Unorm });
    defer port.wgpuTextureRelease(d16);
    const depth = pattern(16 * 16 * 2, 8);
    write(rig, at(d16, 0, 0, 0, 0, all), &depth, 32, 16, size(16, 16, 1));
    try t.expectEqualSlices(u8, &depth, try read(rig, at(d16, 0, 0, 0, 0, all), size(16, 16, 1), 2, &buf));
    // A depth texture copied whole into another, planes and all.
    const copy = texture(rig, .{ .width = 16, .height = 16, .format = c.WGPUTextureFormat_Depth16Unorm });
    defer port.wgpuTextureRelease(copy);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(d16, 0, 0, 0, 0, all), &at(copy, 0, 0, 0, 0, all), &size(16, 16, 1));
    submit(rig, enc);
    try t.expectEqualSlices(u8, &depth, try read(rig, at(copy, 0, 0, 0, 0, all), size(16, 16, 1), 2, &buf));
    // In from an offset off the placement, and out to another.
    var staged: [4 + 256 * 16]u8 = @splat(0);
    for (0..16) |y| @memcpy(staged[4 + y * 256 ..][0..32], depth[y * 32 ..][0..32]);
    const up = rig.filled(buf_src, &staged);
    defer port.wgpuBufferRelease(up);
    const d2 = texture(rig, .{ .width = 16, .height = 16, .format = c.WGPUTextureFormat_Depth16Unorm });
    defer port.wgpuTextureRelease(d2);
    const enc2 = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const from: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = 4, .bytesPerRow = 256, .rowsPerImage = 16 }, .buffer = up };
    port.wgpuCommandEncoderCopyBufferToTexture(enc2, &from, &at(d2, 0, 0, 0, 0, all), &size(16, 16, 1));
    submit(rig, enc2);
    try t.expectEqualSlices(u8, &depth, try readAt(rig, at(d2, 0, 0, 0, 0, all), size(16, 16, 1), 2, 772, &buf));
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

/// A clear pass on one layer of an array texture stores its colour there and nowhere else; a discarded one reads zeros after.
fn clearPasses(rig: *Rig) !void {
    const tex = texture(rig, .{ .width = 8, .height = 8, .depth = 3, .usage = copy_src | attachment });
    defer port.wgpuTextureRelease(tex);
    const one: c.WGPUTextureViewDescriptor = .{ .dimension = c.WGPUTextureViewDimension_2D, .baseArrayLayer = 1, .arrayLayerCount = 1, .mipLevelCount = 1 };
    const v1 = port.wgpuTextureCreateView(tex, &one);
    defer port.wgpuTextureViewRelease(v1);
    var two = one;
    two.baseArrayLayer = 2;
    const v2 = port.wgpuTextureCreateView(tex, &two);
    defer port.wgpuTextureViewRelease(v2);
    clearPass(rig, v1, c.WGPUStoreOp_Store);
    clearPass(rig, v2, c.WGPUStoreOp_Discard);
    var buf: [8 * 8 * 4 * 3]u8 = undefined;
    const got = try read(rig, at(tex, 0, 0, 0, 0, all), size(8, 8, 3), 4, &buf);
    try t.expect(std.mem.allEqual(u8, got[0..256], 0));
    for (0..64) |i| try t.expectEqualSlices(u8, &.{ 51, 102, 153, 204 }, got[256 + i * 4 ..][0..4]);
    try t.expect(std.mem.allEqual(u8, got[512..], 0));
    try t.expectEqual(@as(usize, 0), rig.result.errors);
}

const scenarios = .{ writeAndRead, unalignedOffsets, textureCopies, zeroInit, depthStencil, clearPasses };

test "textures move texels on the fake: writeTexture, unaligned footprints, texture copies, zero-init, depth and stencil, clears" {
    inline for (scenarios) |s| {
        var rig: Rig = undefined;
        try rig.init(.{});
        try s(&rig);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "textures move texels on the system's D3D12, on the GPU and on WARP (skips off Windows)" {
    if (comptime !d3d.is_windows) return error.SkipZigTest;
    for ([_]c.WGPURequestAdapterOptions{ bt.d3d12_only, bt.warp_only }) |options| {
        inline for (scenarios) |s| {
            var rig: Rig = undefined;
            try rig.initOn(try instance_mod.createSystem(), options);
            defer rig.deinit();
            s(&rig) catch |e| {
                std.debug.print("texture scenario {s} failed on {s}\n", .{ @typeName(@TypeOf(s)), if (options.forceFallbackAdapter != 0) "WARP" else "the GPU" });
                return e;
            };
        }
    }
}

// ---------------------------------------------------------------- what the fake sees

test "a texture is placed in a heap of its category at the alignment D3D12 gives, and a multisampled one on 4 MiB" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const dev = &rig.result.devicePtr().hal.d3d12;
    const plain = texture(&rig, .{ .width = 4, .height = 4 });
    const target = texture(&rig, .{ .width = 4, .height = 4, .usage = attachment });
    const depth = texture(&rig, .{ .width = 4, .height = 4, .format = c.WGPUTextureFormat_Depth24Plus, .usage = attachment });
    const ms = texture(&rig, .{ .width = 4, .height = 4, .samples = 4, .usage = attachment });
    try t.expectEqual(@as(usize, 0), rig.result.errors);
    try t.expectEqual(@as(u32, 4), fake.seen.textures_made);
    const def = @backingInt(d3d_buffer.MemoryType.default);
    try t.expectEqual(@as(usize, 1), dev.memory.blockCount(def, @backingInt(d3d_buffer.Category.texture)));
    try t.expectEqual(@as(usize, 1), dev.memory.blockCount(def, @backingInt(d3d_buffer.Category.target)));
    const half = &object.cast(texture_mod.Texture, ms, "test").hal.?.d3d12;
    try t.expectEqual(@as(u64, 0), half.allocation.?.offset % dc.D3D12_DEFAULT_MSAA_RESOURCE_PLACEMENT_ALIGNMENT);
    try t.expect(half.owned());
    for ([_]c.WGPUTexture{ plain, target, depth, ms }) |x| port.wgpuTextureRelease(x);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a copy within one texture moves only its subresources apart, and the next use gathers them again" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const tex = texture(&rig, .{ .width = 4, .height = 4, .depth = 3 });
    const data = pattern(192, 2);
    write(&rig, at(tex, 0, 0, 0, 0, all), &data, 16, 4, size(4, 4, 3));
    _ = port.wgpuDevicePoll(rig.dev, 1, null);
    const before = fake.seen.subresource_transitions;
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(tex, 0, 0, 0, 0, all), &at(tex, 0, 0, 0, 2, all), &size(4, 4, 1));
    submit(&rig, enc);
    // From COPY_DEST (the write): the source layer alone moves to COPY_SOURCE.
    try t.expectEqual(before + 1, fake.seen.subresource_transitions);
    var buf: [64 * 3]u8 = undefined;
    const got = try read(&rig, at(tex, 0, 0, 0, 0, all), size(4, 4, 3), 4, &buf);
    try t.expectEqualSlices(u8, got[0..64], got[128..192]);
    // The read gathers them: the two layers still in COPY_DEST move, one at a time.
    try t.expectEqual(before + 3, fake.seen.subresource_transitions);
    port.wgpuTextureRelease(tex);
    rig.deinit();
    try fake.expectNothingLive();
}

test "the fake refuses a footprint off its 512-byte placement or 256-byte pitch, or past its buffer" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const dev = &rig.result.devicePtr().hal.d3d12;
    const tex = texture(&rig, .{ .width = 4, .height = 4 });
    const b = rig.buffer(buf_src, 4096);
    const resource = object.cast(@import("../buffer.zig").Buffer, b, "test").hal.?.d3d12.resource;
    const tex_resource = object.cast(texture_mod.Texture, tex, "test").hal.?.d3d12.resource;
    const cmd = try dev.beginCommands();
    var dst: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = tex_resource, .Type = dc.D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX };
    dst.unnamed_0.SubresourceIndex = 0;
    const Bad = struct { offset: u64, pitch: u32, height: u32 = 4 };
    for ([_]Bad{ .{ .offset = 256, .pitch = 256 }, .{ .offset = 0, .pitch = 128 }, .{ .offset = 3584, .pitch = 256 } }) |bad| {
        var src: dc.D3D12_TEXTURE_COPY_LOCATION = .{ .pResource = resource, .Type = dc.D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT };
        src.unnamed_0.PlacedFootprint = .{ .Offset = bad.offset, .Footprint = .{ .Format = dc.DXGI_FORMAT_R8G8B8A8_UNORM, .Width = 4, .Height = bad.height, .Depth = 1, .RowPitch = bad.pitch } };
        d3d.invoke(cmd.list, "CopyTextureRegion", .{ &dst, @as(dc.UINT, 0), @as(dc.UINT, 0), @as(dc.UINT, 0), &src, null });
    }
    try t.expectEqual(@as(u32, 3), fake.seen.bad_footprints);
    try t.expectEqual(@as(u32, 3), gpu.log.violations);
    gpu.log.violations = 0; // seen; the teardown checks for others
    dev.recycleCommands(cmd);
    port.wgpuBufferRelease(b);
    port.wgpuTextureRelease(tex);
    rig.deinit();
    // The deferred releases ran already; nothing else broke a rule.
    try fake.expectNothingLive();
}

test "a texture released while the GPU uses it is freed once that submission retires" {
    var rig: Rig = undefined;
    try rig.init(.{ .auto_complete = false });
    const tex = texture(&rig, .{ .width = 4, .height = 4 });
    const data = pattern(64, 1);
    write(&rig, at(tex, 0, 0, 0, 0, all), &data, 16, 4, size(4, 4, 1));
    port.wgpuQueueSubmit(rig.queue, 0, null);
    port.wgpuTextureRelease(tex);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    const live = fake.seen.live_resources;
    fake.setCompleted(fake.seen.last_signal);
    _ = port.wgpuDevicePoll(rig.dev, 0, null);
    try t.expect(fake.seen.live_resources < live);
    rig.deinit();
    try fake.expectNothingLive();
}

test "a texture that cannot be placed, or whose memory or resource fails, is invalid with an out-of-memory error" {
    for ([_][]const u8{ "CreateHeap", "CreatePlacedResource" }) |method| {
        var rig: Rig = undefined;
        // The device's zeroed buffer is committed, so the texture's heap and resource are the first of each.
        try rig.init(.{ .fail_method = method });
        const tex = texture(&rig, .{ .width = 4, .height = 4 });
        try t.expectEqual(@as(usize, 1), rig.result.errors);
        try t.expectEqualStrings("In wgpuDeviceCreateTexture: cannot create a 4x4 texture: OutOfDeviceMemory", rig.result.error_text[0..rig.result.error_len]);
        port.wgpuTextureRelease(tex);
        rig.deinit();
        try fake.expectNothingLive();
    }
    fault.reset();
    defer fault.reset();
    for ([_]fault.DriverFault{ .allocate_memory, .create_object }) |f| {
        var rig: Rig = undefined;
        try rig.init(.{});
        fault.failDriver(f, 0);
        const tex = texture(&rig, .{ .width = 4, .height = 4 });
        try t.expect(fault.driverInjected());
        try t.expectEqual(@as(usize, 1), rig.result.errors);
        port.wgpuTextureRelease(tex);
        rig.deinit();
        try fake.expectNothingLive();
    }
}

test "the device's formats are what CheckFeatureSupport says, and a format it lacks makes no texture" {
    var rig: Rig = undefined;
    try rig.init(.{ .adapters = &.{.{ .name = "Arc", .missing_formats = &.{dc.DXGI_FORMAT_R16G16_FLOAT} }} });
    const formats = &rig.result.devicePtr().adapter.formats;
    const r = @import("../format.zig").resolve(rgba8, formats).?;
    try t.expectEqual(@as(u32, dc.DXGI_FORMAT_R8G8B8A8_UNORM), r.native);
    try t.expect(r.caps.contains(.color_attachment) and r.caps.contains(.storage_write));
    try t.expect(@import("../format.zig").resolve(c.WGPUTextureFormat_RG16Float, formats) == null);
    const tex = texture(&rig, .{ .width = 4, .height = 4, .format = c.WGPUTextureFormat_RG16Float });
    try t.expectEqual(@as(usize, 1), rig.result.errors);
    port.wgpuTextureRelease(tex);
    rig.deinit();
    try fake.expectNothingLive();
}

test "an attachment view holds a render-target or depth-stencil view, any other none, and each goes with its view" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const color = texture(&rig, .{ .width = 4, .height = 4, .depth = 2, .usage = attachment | binding });
    const depth = texture(&rig, .{ .width = 4, .height = 4, .format = c.WGPUTextureFormat_Depth24PlusStencil8, .usage = attachment });
    const layer: c.WGPUTextureViewDescriptor = .{ .dimension = c.WGPUTextureViewDimension_2D, .baseArrayLayer = 1, .arrayLayerCount = 1, .mipLevelCount = 1 };
    const cv = port.wgpuTextureCreateView(color, &layer);
    const whole = port.wgpuTextureCreateView(color, null);
    const dv = port.wgpuTextureCreateView(depth, null);
    const Heap = @import("texture.zig").Heap;
    const half = struct {
        fn of(v: c.WGPUTextureView) *const @import("texture.zig").TextureView {
            return &object.cast(texture_mod.TextureView, v, "test").hal.?.d3d12;
        }
    }.of;
    try t.expectEqual(Heap.rtv, half(cv).heap);
    try t.expectEqual(@as(u32, 1), half(cv).sub);
    try t.expectEqual(Heap.none, half(whole).heap);
    try t.expectEqual(Heap.dsv, half(dv).heap);
    const dev = &rig.result.devicePtr().hal.d3d12;
    const rtv_free = dev.rtvs.freeCount();
    port.wgpuTextureViewRelease(cv);
    try t.expectEqual(rtv_free + 1, dev.rtvs.freeCount());
    for ([_]c.WGPUTextureView{ whole, dv }) |v| port.wgpuTextureViewRelease(v);
    port.wgpuTextureRelease(color);
    port.wgpuTextureRelease(depth);
    rig.deinit();
    try fake.expectNothingLive();
}

test "attachment views past a CPU heap's room take a heap more, and each still clears; the heaps go with the device" {
    var rig: Rig = undefined;
    try rig.init(.{});
    const n = @import("texture.zig").rtv_capacity + 8;
    // Arrays of the default limit's 256 layers, a view of each layer.
    const per = 256;
    const arrays = (n + per - 1) / per;
    var textures: [2][arrays]c.WGPUTexture = undefined;
    for (&textures, [_]c.WGPUTextureFormat{ rgba8, c.WGPUTextureFormat_Depth32Float }) |*list, f| {
        for (list) |*tex| tex.* = texture(&rig, .{ .width = 4, .height = 4, .depth = per, .format = f, .usage = attachment });
    }
    var views: [2][n]c.WGPUTextureView = undefined;
    for (&views, textures) |*list, texs| for (list, 0..) |*v, i| {
        v.* = port.wgpuTextureCreateView(texs[i / per], &.{ .dimension = c.WGPUTextureViewDimension_2D, .baseArrayLayer = @intCast(i % per), .arrayLayerCount = 1, .mipLevelCount = 1 });
    };
    try t.expectEqual(@as(usize, 0), rig.result.errors);
    // The last views, in the heaps past the first, are good attachments.
    clearPass(&rig, views[0][n - 1], c.WGPUStoreOp_Store);
    const enc = port.wgpuDeviceCreateCommandEncoder(rig.dev, null);
    const d: c.WGPURenderPassDepthStencilAttachment = .{ .view = views[1][n - 1], .depthLoadOp = c.WGPULoadOp_Clear, .depthStoreOp = c.WGPUStoreOp_Store, .depthClearValue = 1 };
    const none = [0]c.WGPURenderPassColorAttachment{};
    const pass = port.wgpuCommandEncoderBeginRenderPass(enc, &.{ .colorAttachments = &none, .depthStencilAttachment = &d });
    port.wgpuRenderPassEncoderEnd(pass);
    port.wgpuRenderPassEncoderRelease(pass);
    submit(&rig, enc);
    try t.expectEqual(@as(usize, 0), rig.result.errors);
    for (views) |list| for (list) |v| port.wgpuTextureViewRelease(v);
    for (textures) |list| for (list) |tex| port.wgpuTextureRelease(tex);
    rig.deinit();
    try fake.expectNothingLive();
}

// ---------------------------------------------------------------- failure sweeps

/// Every texture path once (`texture_fault_tests.zig`'s scenario on D3D12): textures of each kind, a view, a write, the copies, a
/// clear pass and a destroy; every call may fail and nothing may leak or crash.
fn sweepScenario(parent: std.mem.Allocator) !void {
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
    const queue = port.wgpuDeviceGetQueue(dev);
    defer port.wgpuQueueRelease(queue);
    const mk = struct {
        fn of(d: c.WGPUDevice, w: u32, layers: u32, f: c.WGPUTextureFormat, usage: u64) c.WGPUTexture {
            const td: c.WGPUTextureDescriptor = .{ .usage = usage, .dimension = c.WGPUTextureDimension_2D, .size = .{ .width = w, .height = 4, .depthOrArrayLayers = layers }, .format = f, .mipLevelCount = 1, .sampleCount = 1 };
            return port.wgpuDeviceCreateTexture(d, &td);
        }
    }.of;
    const a = mk(dev, 4, 2, rgba8, copy_src | copy_dst | attachment) orelse return;
    defer port.wgpuTextureRelease(a);
    const b = mk(dev, 4, 1, c.WGPUTextureFormat_Depth24PlusStencil8, copy_src | copy_dst) orelse return;
    defer port.wgpuTextureRelease(b);
    const v = port.wgpuTextureCreateView(a, &.{ .dimension = c.WGPUTextureViewDimension_2D, .mipLevelCount = 1, .arrayLayerCount = 1, .baseArrayLayer = 1 }) orelse return;
    defer port.wgpuTextureViewRelease(v);
    const out_d: c.WGPUBufferDescriptor = .{ .usage = buf_dst | map_read, .size = 2048 };
    const out = port.wgpuDeviceCreateBuffer(dev, &out_d) orelse return;
    defer port.wgpuBufferRelease(out);
    const in_d: c.WGPUBufferDescriptor = .{ .usage = buf_src | buf_dst, .size = 2048 };
    const input = port.wgpuDeviceCreateBuffer(dev, &in_d) orelse return;
    defer port.wgpuBufferRelease(input);
    var data: [64]u8 = undefined;
    for (&data, 0..) |*x, i| x.* = @truncate(i);
    port.wgpuQueueWriteTexture(queue, &at(a, 0, 0, 0, 0, all), &data, data.len, &.{ .offset = 0, .bytesPerRow = 16, .rowsPerImage = 4 }, &size(4, 4, 1));
    port.wgpuQueueWriteTexture(queue, &at(b, 0, 0, 0, 0, c.WGPUTextureAspect_StencilOnly), &data, 16, &.{ .offset = 0, .bytesPerRow = 4, .rowsPerImage = 4 }, &size(4, 4, 1));
    const enc = port.wgpuDeviceCreateCommandEncoder(dev, null) orelse return;
    defer port.wgpuCommandEncoderRelease(enc);
    const att: c.WGPURenderPassColorAttachment = .{ .view = v, .depthSlice = undefined_u32, .loadOp = c.WGPULoadOp_Clear, .storeOp = c.WGPUStoreOp_Discard, .clearValue = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 1 } };
    const pd: c.WGPURenderPassDescriptor = .{ .colorAttachmentCount = 1, .colorAttachments = &att };
    if (port.wgpuCommandEncoderBeginRenderPass(enc, &pd)) |pass| {
        port.wgpuRenderPassEncoderEnd(pass);
        port.wgpuRenderPassEncoderRelease(pass);
    }
    port.wgpuCommandEncoderCopyTextureToTexture(enc, &at(a, 0, 0, 0, 0, all), &at(a, 0, 0, 0, 1, all), &size(4, 4, 1));
    const dst: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = 260, .bytesPerRow = 256, .rowsPerImage = 4 }, .buffer = out };
    port.wgpuCommandEncoderCopyTextureToBuffer(enc, &at(a, 0, 0, 0, 0, all), &dst, &size(4, 4, 1));
    const src: c.WGPUTexelCopyBufferInfo = .{ .layout = .{ .offset = 0, .bytesPerRow = 256, .rowsPerImage = 4 }, .buffer = input };
    port.wgpuCommandEncoderCopyBufferToTexture(enc, &src, &at(a, 0, 0, 0, 0, all), &size(4, 4, 1));
    if (port.wgpuCommandEncoderFinish(enc, null)) |cb| {
        defer port.wgpuCommandBufferRelease(cb);
        port.wgpuQueueSubmit(queue, 1, &[_]c.WGPUCommandBuffer{cb});
    }
    port.wgpuTextureDestroy(b);
    var rec: core_bt.MapRecord = .{};
    _ = port.wgpuBufferMapAsync(out, c.WGPUMapMode_Read, 0, 2048, rec.info(process));
    _ = port.wgpuDevicePoll(dev, 1, null);
    inst.processEvents();
    if (rec.status == c.WGPUMapAsyncStatus_Success) port.wgpuBufferUnmap(out);
}

test "a driver failure at any creation of the texture paths ends cleanly and leaks nothing" {
    fault.reset();
    defer fault.reset();
    for ([_]fault.DriverFault{ .allocate_memory, .create_object }) |f| {
        var k: u64 = 0;
        while (true) : (k += 1) {
            fault.reset();
            fault.failDriver(f, k);
            try sweepScenario(std.heap.page_allocator);
            try fake.expectNothingLive();
            if (!fault.driverInjected()) break;
            try t.expect(k < 50);
        }
        try t.expect(k > 3);
    }
}

test "a host allocation failure at any point of the texture paths ends cleanly and leaks nothing" {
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
