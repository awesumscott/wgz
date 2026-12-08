//! The software GPU the fake drivers share (`docs/design/d3d12-backend.md`, "The fake drivers"): memory (heap bytes, poisoned when
//! a resource is bound to it so a missing zero-init shows), buffers and the hazard records of their byte ranges, images with their
//! texel planes and subresource records, the copies, fills, clears and resolves on those bytes, handle generations, what is in
//! flight, the violation counter, the command trace, and the logs tests read. It names no API: what a driver passes in its own
//! values (an image's format and layout or state, a barrier's masks) is kept opaque, and the hazard rules are `hazard.zig`'s.
//! A fake driver (`vulkan/fake_vk.zig`) checks its API's calls and drives this. Global state, reset by every test; tests run one
//! at a time.
const std = @import("std");
const hazard = @import("hazard.zig");

/// A viewport as a draw runs with it.
pub const Viewport = struct { x: f32, y: f32, width: f32, height: f32, min_depth: f32, max_depth: f32 };

/// A scissor rectangle as a draw runs with it.
pub const Rect = struct { x: i32, y: i32, width: u32, height: u32 };

/// A draw as the fake GPU runs it, with everything that is bound when it does.
pub const Draw = struct {
    indexed: bool,
    /// The vertex count, or the index count of an indexed draw.
    count: u32,
    instances: u32,
    /// The first vertex, or the first index of an indexed draw.
    first: u32,
    base_vertex: i32,
    first_instance: u32,
    /// The pipeline (slot) and the sets bound to each group of its layout (slots).
    pipeline: usize,
    sets: [8]?usize,
    viewport: Viewport,
    scissor: Rect,
    stencil_reference: u32,
    /// The vertex buffer (slot) and offset bound to each binding, and the index buffer with its index type in the driver's value.
    vertex: [16]?struct { buffer: usize, offset: u64 },
    index: ?struct { buffer: usize, offset: u64, index_type: u32 },
};

/// A timestamp the fake GPU wrote: the pool (slot), the query and the stage (the driver's mask).
pub const TimestampRecord = struct { pool: usize, query: u32, stage: u64 };

/// What the first render passes that executed were begun with, for tests to read (`Log.pass_log`). Layouts, load and store ops
/// and the resolve mode are the driver's values; `depth_ops` and `stencil_ops` say the same in terms every fake shares, which with
/// the counts, the aspects and a cleared aspect's value are what `neutral` compares across drivers.
pub const PassRecord = struct {
    /// How an aspect starts and what it keeps.
    pub const Ops = struct { load: Load = .load, store: Store = .store };
    pub const Load = enum { load, clear };
    pub const Store = enum { store, discard, none };

    /// What one fake's record of a pass says that any other's of the same pass must say too.
    pub const Neutral = struct {
        colors: u32,
        samples: u32,
        resolves: u32,
        depth: bool,
        stencil: bool,
        depth_ops: Ops,
        stencil_ops: Ops,
        /// A cleared aspect's clear value, else 0.
        depth_clear: f32,
        stencil_clear: u32,
    };

    /// The record in the terms every fake shares.
    pub fn neutral(self: PassRecord) Neutral {
        return .{
            .colors = self.colors,
            .samples = self.samples,
            .resolves = self.resolves,
            .depth = self.depth,
            .stencil = self.stencil,
            .depth_ops = self.depth_ops,
            .stencil_ops = self.stencil_ops,
            .depth_clear = if (self.depth and self.depth_ops.load == .clear) self.depth_clear else 0,
            .stencil_clear = if (self.stencil and self.stencil_ops.load == .clear) self.stencil_clear else 0,
        };
    }

    colors: u32 = 0,
    /// The sample count the attachments share.
    samples: u32 = 1,
    /// How many color attachments resolve, and the mode of the first.
    resolves: u32 = 0,
    resolve_mode: u32 = 0,
    /// Whether the pass has a depth and a stencil attachment, and what each was begun with.
    depth: bool = false,
    depth_layout: u32 = 0,
    depth_load: u32 = 0,
    depth_store: u32 = 0,
    depth_clear: f32 = 0,
    stencil: bool = false,
    stencil_layout: u32 = 0,
    stencil_load: u32 = 0,
    stencil_store: u32 = 0,
    stencil_clear: u32 = 0,
    depth_ops: Ops = .{},
    stencil_ops: Ops = .{},
};

/// A dispatch as the fake GPU runs it.
pub const Dispatch = struct {
    /// The workgroup counts.
    count: [3]u32,
    /// The pipeline (slot) and the sets bound to each group of its layout (slots).
    pipeline: usize,
    sets: [8]?usize,
};

/// What a dispatch did and what came before it: the memory barrier (the first of the last barrier command) recorded since the
/// previous dispatch, if any, in the driver's masks.
pub const DispatchRecord = struct {
    count: [3]u32 = .{ 0, 0, 0 },
    barrier: bool = false,
    src_stage: u64 = 0,
    src_access: u64 = 0,
    dst_stage: u64 = 0,
    dst_access: u64 = 0,
};

/// What the fake GPU executed, and what it caught.
pub const Log = struct {
    /// Buffer copies and fills executed.
    copies: u32 = 0,
    fills: u32 = 0,
    /// Buffer-image and image-image copies, and clears, executed.
    image_copies: u32 = 0,
    clears: u32 = 0,
    /// Render passes executed and their clears (a CLEAR load op), and attachments stored with DONT_CARE.
    passes: u32 = 0,
    pass_clears: u32 = 0,
    discards: u32 = 0,
    /// The render passes executed (the first sixteen with what they were begun with), and the multisampled attachments resolved.
    pass_log: [16]PassRecord = @splat(.{}),
    resolves: u32 = 0,
    /// The dispatches executed, with a record of the first sixteen.
    dispatches: u32 = 0,
    dispatch_log: [16]DispatchRecord = @splat(.{}),
    /// The draws executed, the first sixteen with what was bound.
    draws: u32 = 0,
    draw_log: [16]?Draw = @splat(null),
    /// Timestamps written, the first sixteen with pool slot, query and stage.
    timestamp_writes: u32 = 0,
    timestamp_log: [16]?TimestampRecord = @splat(null),
    /// Things the driver was asked to do that its API forbids (copies out of range, missing usage, a hazard).
    violations: u32 = 0,
    /// The line of the fake's source whose check tripped last.
    last_violation_line: u32 = 0,
};

/// What the fake GPU executed since the last `reset`.
pub var log: Log = .{};

/// When set, every render pass begun and ended, draw, dispatch, barrier and query command the fake GPU executes appends one line
/// to it (allocated from `page_allocator`), with the state a draw or dispatch runs with: the sequence a refactor of the port must
/// leave as it was (`trace_tests.zig`). `reset` leaves it alone; whoever sets it frees it.
pub var trace: ?*std.ArrayList(u8) = null;

/// Appends one line to `trace`, if it is set.
pub fn traceLine(comptime fmt: []const u8, args: anytype) void {
    const out = trace orelse return;
    out.print(std.heap.page_allocator, fmt ++ "\n", args) catch @panic("fake: out of memory");
}

/// Counts something the driver was asked to do that its API forbids. `where` is the call site, kept so a debugger breakpoint here
/// shows which check of the fake tripped.
pub fn violate(where: std.builtin.SourceLocation) void {
    log.last_violation_line = where.line;
    log.violations += 1;
}

/// Counts a violation when `broken` and returns it, so a check is one line.
pub fn bad(broken: bool, where: std.builtin.SourceLocation) bool {
    if (broken) violate(where);
    return broken;
}

// ---------------------------------------------------------------- handles

/// The kinds of object a command names by handle. A handle carries the generation its slot had when the object was made, and
/// destroying the object bumps the slot's generation (`gens`), so a recorded command that names an object that is gone, whose slot
/// something else may have taken, is caught when it executes (`stale`).
pub const Kind = enum { buffer, image, view, set, pipeline, sampler, query_pool, render_pass, framebuffer };

/// The current generation of every slot of each kind, kept across a destroy and cleared by `reset`.
var gens: [std.enums.values(Kind).len][256]u32 = @splat(@splat(0));

/// The current generation of slot `i` of `kind`.
pub fn gen(kind: Kind, i: usize) u32 {
    return gens[@backingInt(kind)][i];
}

/// Retires slot `i` of `kind`: handles made before this are stale.
pub fn retire(kind: Kind, i: usize) void {
    gens[@backingInt(kind)][i] +%= 1;
}

/// An object a recorded command names, and the generation of its handle.
pub const Ref = struct { kind: Kind, slot: u32, gen: u32 };

/// Whether an object of `refs` has been destroyed since it was named.
pub fn stale(refs: []const Ref) bool {
    for (refs) |r| if (gen(r.kind, r.slot) != r.gen) return true;
    return false;
}

// ---------------------------------------------------------------- memory, buffers and what is in flight

/// A block of device memory.
pub const Mem = struct {
    used: bool = false,
    mapped: bool = false,
    data: []u8 = &.{},
};

/// The byte every resource's memory holds when it is bound, before anything writes it.
pub const poison_byte = 0xAA;

/// The byte an attachment's contents become when a pass discards them.
pub const discard_byte = 0xDD;

/// Device memory, by slot.
pub var mems: [64]Mem = @splat(.{});

/// The highest serial whose work has executed.
pub var executed_through: u64 = 0;
/// Set once the device is lost: the GPU is gone, so nothing is still using what the driver frees.
pub var dead: bool = false;

/// Whether a submission that has not executed yet, the last to use something, is the one that signals `inflight` (destroying it
/// then is a violation, unless the GPU is gone).
pub fn busy(inflight: u64) bool {
    return inflight > executed_through and !dead;
}

/// A buffer.
pub const Buf = struct {
    /// The serial of the last submission that uses it.
    inflight: u64 = 0,
    used: bool = false,
    bound: bool = false,
    size: u64 = 0,
    /// The driver's usage flags.
    usage: u32 = 0,
    mem: usize = 0,
    offset: u64 = 0,
    /// The hazard records of the byte ranges used so far, see `touchBuffer`.
    segs: hazard.Segments = .empty,
    /// Whether a shader may have written it. A fake runs no shader, so what such a buffer holds is not known: an indirect call
    /// reading it is checked for all but the values of its arguments, and runs nothing.
    shader_written: bool = false,
};

/// Buffers, by slot.
pub var bufs: [256]Buf = @splat(.{});

/// Binds buffer `i` to bytes `offset..` of memory `m` and poisons them.
pub fn bindBuffer(i: usize, m: usize, offset: u64) void {
    const b = &bufs[i];
    b.bound = true;
    b.mem = m;
    b.offset = offset;
    b.shader_written = false;
    @memset(mems[m].data[@intCast(offset)..][0..@intCast(b.size)], poison_byte);
}

/// Bytes `[offset, offset + size)` of buffer `i`, or null if it is free, unbound or too small.
pub fn bufferBytes(i: usize, offset: u64, size: u64) ?[]u8 {
    const b = bufs[i];
    if (!b.used or !b.bound or offset + size > b.size) return null;
    return mems[b.mem].data[@intCast(b.offset + offset)..][0..@intCast(size)];
}

/// The bytes the GPU would see in the buffer in slot `index` (slots are handed out lowest first), or null if the slot is free or
/// unbound.
pub fn bufferContents(index: usize) ?[]u8 {
    return bufferBytes(index, 0, bufs[index].size);
}

/// A use `u` of bytes `[lo, hi)` of buffer `i`, of which `written` are the accesses that write: a violation if it is a hazard.
pub fn touchBuffer(i: usize, lo: u64, hi: u64, u: hazard.Scope, written: u64) void {
    if (hazard.useRange(&bufs[i].segs, lo, hi, u, written)) violate(@src());
}

/// Copies `size` bytes from offset `src_offset` of buffer `src` to `dst_offset` of `dst`; both ranges must be in their buffers.
pub fn copyBuffer(src: usize, src_offset: u64, dst: usize, dst_offset: u64, size: u64) void {
    @memcpy(bufferBytes(dst, dst_offset, size).?, bufferBytes(src, src_offset, size).?);
    log.copies += 1;
}

/// Fills bytes `[offset, offset + size)` of buffer `i` with the low byte of `value`, or counts a violation if they are not in it.
pub fn fillBuffer(i: usize, offset: u64, size: u64, value: u32) void {
    const dst = bufferBytes(i, offset, size) orelse return violate(@src());
    for (dst) |*byte| byte.* = @truncate(value);
    log.fills += 1;
}

// ---------------------------------------------------------------- images

/// Where the bytes of one plane (color, depth or stencil) live in a texel, and how many.
pub const PlaneRange = struct { off: u32, size: u32 };

/// An image.
pub const Img = struct {
    used: bool = false,
    bound: bool = false,
    mem: usize = 0,
    offset: u64 = 0,
    /// The driver's format; the fake GPU only needs `texel`.
    format: u32 = 0,
    /// Bytes per texel of the fake's storage, a depth-stencil texel holding its planes side by side.
    texel: u32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    depth: u32 = 1,
    mips: u32 = 1,
    layers: u32 = 1,
    samples: u32 = 1,
    /// The driver's usage flags.
    usage: u32 = 0,
    three_d: bool = false,
    /// Owned by a swapchain: no memory of its own to bind, and it goes back to undefined contents each time it is acquired.
    swap: bool = false,
    /// After a submission waited on this swapchain image's acquire: the stages of the wait (the driver's mask). Until a barrier
    /// whose first scope covers them, any use of the image may overlap the presentation engine's.
    wait_mask: u64 = 0,
    bytes: u64 = 0,
    /// The layout or state after the work that has executed, the driver's value.
    layout: u32 = 0,
    inflight: u64 = 0,
    /// The hazard record of each subresource (mip, layer, depth-or-stencil plane), see `touch`.
    hz: []hazard.Hz = &.{},
};

/// Images, by slot.
pub var imgs: [64]Img = @splat(.{});

/// The size of mip `mip` of a dimension of `v`.
pub fn mipDim(v: u32, mip: u32) u32 {
    return @max(1, v >> @intCast(mip));
}

/// The bytes of one layer of mip `mip` of `im` (all depth slices of a 3D mip, every sample).
pub fn subresourceBytes(im: Img, mip: u32) u64 {
    return @as(u64, mipDim(im.width, mip)) * mipDim(im.height, mip) * (if (im.three_d) mipDim(im.depth, mip) else 1) * im.samples * im.texel;
}

fn imageBytesTotal(im: Img) u64 {
    var total: u64 = 0;
    for (0..im.mips) |m| total += subresourceBytes(im, @intCast(m)) * im.layers;
    return total;
}

fn subresourceOffset(im: Img, mip: u32, layer: u32) u64 {
    var off: u64 = 0;
    for (0..mip) |m| off += subresourceBytes(im, @intCast(m)) * im.layers;
    return off + subresourceBytes(im, mip) * layer;
}

/// Puts a new image `im` in slot `i`, with its size in bytes and a hazard record per subresource.
pub fn createImage(i: usize, im: Img) void {
    var made = im;
    made.used = true;
    made.bytes = imageBytesTotal(made);
    made.hz = std.heap.page_allocator.alloc(hazard.Hz, @as(usize, made.mips) * made.layers * 2) catch @panic("fake: out of memory");
    @memset(made.hz, .{});
    imgs[i] = made;
}

/// Frees slot `i`'s image.
pub fn destroyImage(i: usize) void {
    std.heap.page_allocator.free(imgs[i].hz);
    imgs[i] = .{};
}

/// Binds image `i` to bytes `offset..` of memory `m` and poisons them.
pub fn bindImage(i: usize, m: usize, offset: u64) void {
    const im = &imgs[i];
    im.bound = true;
    im.mem = m;
    im.offset = offset;
    @memset(mems[m].data[@intCast(offset)..][0..@intCast(im.bytes)], poison_byte);
}

/// The bytes of mip `mip`, array layer `layer` of image `i` (all depth slices of a 3D mip), or null if the image is not bound.
pub fn subresourceBytesOf(i: usize, mip: u32, layer: u32) ?[]u8 {
    const im = imgs[i];
    if (!im.used or !im.bound or mip >= im.mips or layer >= im.layers) return null;
    return mems[im.mem].data[@intCast(im.offset + subresourceOffset(im, mip, layer))..][0..@intCast(subresourceBytes(im, mip))];
}

/// The whole contents of the image in slot `index` as the GPU would see them (mip-major, then layer), or null if the slot is free
/// or unbound.
pub fn imageContents(index: usize) ?[]u8 {
    const im = imgs[index];
    if (!im.used or !im.bound) return null;
    return mems[im.mem].data[@intCast(im.offset)..][0..@intCast(im.bytes)];
}

/// The bytes of one mip of one array layer of the image in slot `index`.
pub fn imageSubresource(index: usize, mip: u32, layer: u32) ?[]u8 {
    return subresourceBytesOf(index, mip, layer);
}

/// Whether the slot holds a live image.
pub fn imageLive(index: usize) bool {
    return imgs[index].used;
}

/// Width, height and depth of the image in slot `index`.
pub fn imageSize(index: usize) [3]u32 {
    const im = imgs[index];
    return .{ im.width, im.height, im.depth };
}

/// Checks and records a use `u` (of which `written` are the accesses that write) of the planes `planes` (color or depth, stencil)
/// of the subresources `mips` levels from `mip` and `layers` layers from `layer` of image `i`: a violation if it is a hazard, or
/// if the image is still waited on by a swapchain acquire no barrier has covered.
pub fn touch(i: usize, mip: u32, mips: u32, layer: u32, layers: u32, planes: [2]bool, u: hazard.Scope, written: u64) void {
    const im = &imgs[i];
    if (im.wait_mask != 0) violate(@src()); // used before a barrier chained to the acquire wait
    if (mip + mips > im.mips or layer + layers > im.layers) return; // out of range: the caller counts that
    if (hazard.useSubresources(im.hz, im.layers, mip, mips, layer, layers, planes, u, written)) violate(@src());
}

/// A buffer-image copy region the driver has checked: one mip, `layers` layers from `base_layer`, the box `extent` at `offset`,
/// one plane, and the buffer's layout of it from `buf_offset`.
pub const BufferImageCopy = struct {
    to_image: bool,
    buf: usize,
    img: usize,
    mip: u32,
    base_layer: u32,
    layers: u32,
    offset: [3]u32,
    extent: [3]u32,
    buf_offset: u64,
    /// Texels a buffer row holds, and rows a slice.
    row_texels: u64,
    rows: u64,
    plane: PlaneRange,
};

/// Copies a region between a buffer and an image texel by texel; a byte range missing is a violation and ends the copy.
pub fn copyBufferImage(c: BufferImageCopy) void {
    const im = imgs[c.img];
    const mw = mipDim(im.width, c.mip);
    const mh = mipDim(im.height, c.mip);
    const texel = c.plane.size;
    const e = c.extent;
    const o = c.offset;
    var layer: u32 = 0;
    while (layer < c.layers) : (layer += 1) {
        const data = subresourceBytesOf(c.img, c.mip, c.base_layer + layer) orelse return violate(@src());
        var z: u32 = 0;
        while (z < e[2]) : (z += 1) {
            var y: u32 = 0;
            while (y < e[1]) : (y += 1) {
                const slice_index = @as(u64, layer) * e[2] + z;
                const buf_off = c.buf_offset + (slice_index * c.rows + y) * c.row_texels * texel;
                const row_len = @as(u64, e[0]) * texel;
                const bytes = bufferBytes(c.buf, buf_off, row_len) orelse return violate(@src());
                var x: u32 = 0;
                while (x < e[0]) : (x += 1) {
                    const img_texel = ((@as(u64, o[2]) + z) * mh + (@as(u64, o[1]) + y)) * mw + @as(u64, o[0]) + x;
                    const img_off = img_texel * im.texel + c.plane.off;
                    const b = bytes[x * texel ..][0..texel];
                    const d = data[@intCast(img_off)..][0..texel];
                    if (c.to_image) @memcpy(d, b) else @memcpy(b, d);
                }
            }
        }
    }
}

/// An image-image copy region the driver has checked: `layers` layers of one mip of each, the box `extent`, one plane.
pub const ImageCopy = struct {
    src: usize,
    dst: usize,
    src_mip: u32,
    dst_mip: u32,
    src_layer: u32,
    dst_layer: u32,
    layers: u32,
    src_offset: [3]u32,
    dst_offset: [3]u32,
    extent: [3]u32,
    plane: PlaneRange,
};

/// Copies a region between two images (or within one) texel by texel.
pub fn copyImageImage(c: ImageCopy) void {
    const src = imgs[c.src];
    const dst = imgs[c.dst];
    const sw = mipDim(src.width, c.src_mip);
    const sh = mipDim(src.height, c.src_mip);
    const dw = mipDim(dst.width, c.dst_mip);
    const dh = mipDim(dst.height, c.dst_mip);
    const so = c.src_offset;
    const d_o = c.dst_offset;
    const e = c.extent;
    const pl = c.plane;
    const tb = src.texel;
    var layer: u32 = 0;
    while (layer < c.layers) : (layer += 1) {
        const sdata = subresourceBytesOf(c.src, c.src_mip, c.src_layer + layer).?;
        const ddata = subresourceBytesOf(c.dst, c.dst_mip, c.dst_layer + layer).?;
        var z: u32 = 0;
        while (z < e[2]) : (z += 1) {
            var y: u32 = 0;
            while (y < e[1]) : (y += 1) {
                var x: u32 = 0;
                while (x < e[0]) : (x += 1) {
                    const s_off = (((@as(u64, so[2]) + z) * sh + @as(u64, so[1]) + y) * sw + @as(u64, so[0]) + x) * tb + pl.off;
                    const d_off = (((@as(u64, d_o[2]) + z) * dh + @as(u64, d_o[1]) + y) * dw + @as(u64, d_o[0]) + x) * tb + pl.off;
                    // The source may be the destination: copy through a small buffer so overlapping texels behave.
                    var tmp: [16]u8 = undefined;
                    @memcpy(tmp[0..pl.size], sdata[@intCast(s_off)..][0..pl.size]);
                    @memcpy(ddata[@intCast(d_off)..][0..pl.size], tmp[0..pl.size]);
                }
            }
        }
    }
}

/// Sets every texel of mip `mip`, layer `layer` of image `im_index` to `texel`: only the bytes of `plane` when given, else whole
/// texels. Counts a violation if the image is not bound.
pub fn fillSubresource(im_index: usize, mip: u32, layer: u32, plane: ?PlaneRange, texel: []const u8) void {
    const data = subresourceBytesOf(im_index, mip, layer) orelse return violate(@src());
    const tb = imgs[im_index].texel;
    var i: usize = 0;
    while (i < data.len) : (i += tb) {
        if (plane) |p| {
            @memcpy(data[i + p.off ..][0..p.size], texel[0..p.size]);
        } else @memcpy(data[i..][0..tb], texel[0..tb]);
    }
}

/// What a resolve of a multisampled texel gives: the average of its samples per byte when `averages` (8-bit unorm channels), else
/// the first sample when all agree (the fake models no other averaging, and counts a differing set as a violation).
fn resolveTexel(averages: bool, samples: []const u8, out: []u8) void {
    const tb = out.len;
    const count = samples.len / tb;
    if (averages) {
        for (out, 0..) |*byte, k| {
            var sum: u32 = 0;
            for (0..count) |s| sum += samples[s * tb + k];
            byte.* = @intCast((sum + count / 2) / count);
        }
        return;
    }
    for (1..count) |s| _ = bad(!std.mem.eql(u8, samples[0..tb], samples[s * tb ..][0..tb]), @src());
    @memcpy(out, samples[0..tb]);
}

/// Resolves mip `src_mip`, layer `src_layer` of the multisampled image `src` into the subresource of `dst`, texel by texel (see
/// `resolveTexel` for `averages`). Counts a violation if either is unbound or their sizes do not match.
pub fn resolve(src: usize, src_mip: u32, src_layer: u32, dst: usize, dst_mip: u32, dst_layer: u32, averages: bool) void {
    const from = subresourceBytesOf(src, src_mip, src_layer) orelse return violate(@src());
    const to = subresourceBytesOf(dst, dst_mip, dst_layer) orelse return violate(@src());
    const tb = imgs[src].texel;
    const n = imgs[src].samples;
    if (bad(from.len != to.len * n, @src())) return;
    var texel: usize = 0;
    while (texel * tb < to.len) : (texel += 1) resolveTexel(averages, from[texel * n * tb ..][0 .. n * tb], to[texel * tb ..][0..tb]);
    log.resolves += 1;
}

/// Clears the software GPU: logs, memory, buffers, images, generations and what was in flight. `trace` stays.
pub fn reset() void {
    log = .{};
    executed_through = 0;
    dead = false;
    for (&bufs) |*b| b.segs.deinit(std.heap.page_allocator);
    for (&imgs) |*im| std.heap.page_allocator.free(im.hz);
    gens = @splat(@splat(0));
    for (&mems) |*m| {
        if (m.used) std.heap.page_allocator.free(m.data);
        m.* = .{};
    }
    bufs = @splat(.{});
    imgs = @splat(.{});
}

// ---------------------------------------------------------------- tests

const t = std.testing;

/// Memory slot 0 of `size` bytes.
fn memory(size: usize) void {
    mems[0] = .{ .used = true, .data = std.heap.page_allocator.alloc(u8, size) catch @panic("fake: out of memory") };
}

test "binding poisons a resource's bytes, and a copy and a fill write them" {
    reset();
    defer reset();
    memory(64);
    bufs[0] = .{ .used = true, .size = 16 };
    bufs[1] = .{ .used = true, .size = 16 };
    bindBuffer(0, 0, 0);
    bindBuffer(1, 0, 32);
    try t.expectEqualSlices(u8, &@as([16]u8, @splat(poison_byte)), bufferContents(1).?);
    fillBuffer(0, 4, 8, 0x1234);
    copyBuffer(0, 0, 1, 4, 12);
    try t.expectEqualSlices(u8, &[_]u8{ 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA, 0x34, 0x34, 0x34, 0x34, 0x34, 0x34, 0x34, 0x34 }, bufferContents(1).?);
    try t.expectEqual(@as(u32, 1), log.copies);
    try t.expectEqual(@as(u32, 1), log.fills);
    try t.expect(bufferBytes(0, 8, 16) == null);
    fillBuffer(0, 8, 16, 0); // past the end
    try t.expectEqual(@as(u32, 1), log.violations);
    try t.expect(bufferContents(2) == null); // a free slot
}

test "a buffer use after a write no barrier made visible is a violation, counted at the line of the check" {
    reset();
    defer reset();
    bufs[0] = .{ .used = true, .size = 16 };
    touchBuffer(0, 0, 16, .{ .stage = 1, .access = 2 }, 2);
    try t.expectEqual(@as(u32, 0), log.violations);
    touchBuffer(0, 0, 4, .{ .stage = 1, .access = 1 }, 0);
    try t.expectEqual(@as(u32, 1), log.violations);
    try t.expect(log.last_violation_line != 0);
}

test "an image keeps its subresources mip-major, then layer, and copies, fills and resolves move texels" {
    reset();
    defer reset();
    memory(256);
    createImage(0, .{ .texel = 4, .width = 4, .height = 2, .mips = 2, .layers = 2 });
    try t.expectEqual(@as(u64, (4 * 2 + 2 * 1) * 4 * 2), imgs[0].bytes);
    try t.expect(imageContents(0) == null); // not bound
    bindImage(0, 0, 0);
    try t.expect(imageLive(0));
    try t.expectEqual([3]u32{ 4, 2, 1 }, imageSize(0));
    try t.expectEqual(@as(usize, 32), imageSubresource(0, 0, 1).?.len);
    try t.expectEqual(@as(usize, 8), imageSubresource(0, 1, 0).?.len);
    try t.expectEqual(@intFromPtr(imageContents(0).?.ptr) + 64, @intFromPtr(imageSubresource(0, 1, 0).?.ptr));

    fillSubresource(0, 1, 1, null, &.{ 1, 2, 3, 4 });
    try t.expectEqualSlices(u8, &.{ 1, 2, 3, 4, 1, 2, 3, 4 }, imageSubresource(0, 1, 1).?);
    fillSubresource(0, 1, 1, .{ .off = 3, .size = 1 }, &.{9}); // one plane of each texel
    try t.expectEqualSlices(u8, &.{ 1, 2, 3, 9, 1, 2, 3, 9 }, imageSubresource(0, 1, 1).?);

    // A buffer row to texel (1, 1) of mip 0, layer 0 and back out of mip 1, layer 1.
    bufs[0] = .{ .used = true, .size = 16 };
    bindBuffer(0, 0, 160);
    @memcpy(bufferContents(0).?[0..4], &[_]u8{ 5, 6, 7, 8 });
    copyBufferImage(.{ .to_image = true, .buf = 0, .img = 0, .mip = 0, .base_layer = 0, .layers = 1, .offset = .{ 1, 1, 0 }, .extent = .{ 1, 1, 1 }, .buf_offset = 0, .row_texels = 1, .rows = 1, .plane = .{ .off = 0, .size = 4 } });
    try t.expectEqualSlices(u8, &.{ 5, 6, 7, 8 }, imageSubresource(0, 0, 0).?[(4 + 1) * 4 ..][0..4]);
    copyBufferImage(.{ .to_image = false, .buf = 0, .img = 0, .mip = 1, .base_layer = 1, .layers = 1, .offset = .{ 0, 0, 0 }, .extent = .{ 2, 1, 1 }, .buf_offset = 8, .row_texels = 2, .rows = 1, .plane = .{ .off = 0, .size = 4 } });
    try t.expectEqualSlices(u8, &.{ 1, 2, 3, 9, 1, 2, 3, 9 }, bufferContents(0).?[8..16]);

    // Overlapping texels of one subresource copy as if through a temporary.
    copyImageImage(.{ .src = 0, .dst = 0, .src_mip = 0, .dst_mip = 0, .src_layer = 0, .dst_layer = 0, .layers = 1, .src_offset = .{ 1, 1, 0 }, .dst_offset = .{ 2, 1, 0 }, .extent = .{ 1, 1, 1 }, .plane = .{ .off = 0, .size = 4 } });
    try t.expectEqualSlices(u8, &.{ 5, 6, 7, 8, 5, 6, 7, 8 }, imageSubresource(0, 0, 0).?[(4 + 1) * 4 ..][0..8]);

    // A resolve averages 8-bit samples, or takes the first when they agree and counts a violation when they do not.
    createImage(1, .{ .texel = 1, .width = 1, .height = 1, .samples = 4 });
    bindImage(1, 0, 176);
    createImage(2, .{ .texel = 1, .width = 1, .height = 1 });
    bindImage(2, 0, 180);
    @memcpy(imageSubresource(1, 0, 0).?, &[_]u8{ 10, 20, 30, 41 });
    resolve(1, 0, 0, 2, 0, 0, true);
    try t.expectEqual(@as(u8, 25), imageSubresource(2, 0, 0).?[0]);
    resolve(1, 0, 0, 2, 0, 0, false);
    try t.expectEqual(@as(u8, 10), imageSubresource(2, 0, 0).?[0]);
    try t.expectEqual(@as(u32, 3), log.violations);
    try t.expectEqual(@as(u32, 2), log.resolves);
    resolve(1, 0, 0, 0, 0, 0, true); // sizes that do not match
    try t.expectEqual(@as(u32, 4), log.violations);

    destroyImage(2);
    try t.expect(!imageLive(2));
}

test "an image use waits for the acquire's barrier, and disjoint subresources do not conflict" {
    reset();
    defer reset();
    createImage(0, .{ .texel = 4, .width = 1, .height = 1, .layers = 2 });
    touch(0, 0, 1, 0, 1, .{ true, false }, .{ .stage = 1, .access = 2 }, 2);
    touch(0, 0, 1, 1, 1, .{ true, false }, .{ .stage = 1, .access = 2 }, 2);
    try t.expectEqual(@as(u32, 0), log.violations);
    touch(0, 0, 1, 0, 1, .{ true, false }, .{ .stage = 1, .access = 1 }, 0);
    try t.expectEqual(@as(u32, 1), log.violations);
    touch(0, 0, 1, 0, 3, .{ true, false }, .{ .stage = 1, .access = 1 }, 0); // out of range: the caller's to count
    try t.expectEqual(@as(u32, 1), log.violations);
    imgs[0].wait_mask = 1;
    touch(0, 0, 1, 1, 1, .{ false, true }, .{ .stage = 1, .access = 1 }, 0);
    try t.expectEqual(@as(u32, 2), log.violations);
}

test "a handle made before its slot was retired is stale, and a reset forgets the generations" {
    reset();
    defer reset();
    const refs = [_]Ref{.{ .kind = .sampler, .slot = 3, .gen = gen(.sampler, 3) }};
    try t.expect(!stale(&refs));
    retire(.sampler, 3);
    try t.expect(stale(&refs));
    try t.expect(!busy(0));
    executed_through = 1;
    try t.expect(busy(2));
    dead = true;
    try t.expect(!busy(2));
    reset();
    try t.expect(!stale(&refs));
}

test "the trace takes a line only while it is set" {
    traceLine("dropped {d}", .{1});
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.heap.page_allocator);
    const saved = trace;
    defer trace = saved;
    trace = &out;
    traceLine("kept {d}", .{2});
    try t.expectEqualStrings("kept 2\n", out.items);
}
