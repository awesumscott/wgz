//! Acid-style output check shared by every target: a few composite scenes, each a grid of 32x32 tiles with one feature per
//! tile (copies, compute, MSAA, depth and stencil, blending, texture formats and sampling). Every target renders the same
//! commands with `render`, maps the returned readback buffer its own way (blocking on native, `mapAsync` on web) and
//! compares each tile to a checked-in reference with `compareTile`. Only `wgz.gpu` is used, so this builds for native and
//! wasm32-freestanding, and it allocates nothing.
//!
//! The reference is wgpu-native's output on lavapipe (`zig build acid-baseline` writes `src/acid/ref/<scene>.png`), reviewed
//! once by eye. A target that disagrees is investigated, never re-baselined. Tolerance is per tile: `tol.max_diff` is the
//! largest per-channel difference a pixel may have, `tol.max_outliers` how many pixels may exceed it; both default to 0
//! (bitwise equal) and every non-zero one carries its reason in `Tol.reason`.
const std = @import("std");
const gpu = @import("gpu.zig");
const png = @import("png.zig");
const wgz_shaders = @import("wgz_shaders");

/// Side of a tile in pixels.
pub const tile_px: u32 = 32;
/// Tiles per scene row; every scene is this many tiles wide.
pub const cols: u32 = 4;
/// Scene width in pixels.
pub const width: u32 = cols * tile_px;
/// Bytes per scene row in the readback buffer (a multiple of 256, so no padding is needed).
pub const row_bytes: u32 = width * 4;
/// Most rows of tiles a scene may have.
pub const max_rows: u32 = 4;
/// Size of the largest scene image in bytes.
pub const max_image_bytes: usize = row_bytes * tile_px * max_rows;

/// Errors from recording and rendering a scene.
pub const Error = gpu.Error;

/// How far a tile may differ from its reference.
pub const Tol = struct {
    /// Largest allowed absolute difference of any channel (0 = bitwise equal).
    max_diff: u8 = 0,
    /// Pixels allowed to exceed `max_diff`.
    max_outliers: u32 = 0,
    /// Why this tolerance is not zero (required whenever either field is non-zero).
    reason: []const u8 = "",
};

/// One feature, drawn into one grid cell. `record` encodes its commands through the `Recorder` and ends with `Recorder.emit`.
pub const Tile = struct {
    name: []const u8,
    tol: Tol = .{},
    record: *const fn (*Recorder) Error!void,
};

/// A named grid of tiles.
pub const Scene = struct {
    name: []const u8,
    tiles: []const Tile,

    /// Rows of tiles.
    pub fn rows(self: *const Scene) u32 {
        return @intCast((self.tiles.len + cols - 1) / cols);
    }
    /// Image height in pixels.
    pub fn height(self: *const Scene) u32 {
        return self.rows() * tile_px;
    }
    /// Bytes of the readback buffer and of the image.
    pub fn byteSize(self: *const Scene) usize {
        return @as(usize, row_bytes) * self.height();
    }
};

/// Recording context handed to a tile: the device, the scene's shared encoder, and where the tile's pixels go.
pub const Recorder = struct {
    device: gpu.Device,
    queue: gpu.Queue,
    enc: gpu.CommandEncoder,
    dst: gpu.Buffer,
    cell_x: u32,
    cell_y: u32,
    /// Whether a tile may take its feature's path (see `renderWith`).
    use_features: bool = true,

    /// Whether the tile draws with `f`: the device has it and the run allows features.
    fn has(self: *const Recorder, comptime f: gpu.Feature) bool {
        return self.use_features and self.device.hasFeature(f);
    }

    /// A fresh tile-sized RGBA8 texture to render or copy into.
    fn target(self: *Recorder) Error!gpu.Texture {
        return self.device.createTexture(.{ .size = .{ .width = tile_px, .height = tile_px }, .format = .rgba8_unorm, .usage = .{ .render_attachment = true, .copy_src = true, .copy_dst = true } });
    }

    /// Copies `tex` (a `target`) into this tile's cell of the scene readback buffer.
    fn emit(self: *Recorder, tex: gpu.Texture) void {
        const offset = (@as(u64, self.cell_y) * tile_px * row_bytes) + @as(u64, self.cell_x) * tile_px * 4;
        self.enc.copyTextureToBuffer(.{ .texture = tex }, self.dst, .{ .offset = offset, .bytes_per_row = row_bytes, .rows_per_image = tile_px }, .{ .width = tile_px, .height = tile_px });
    }

    fn clearPass(self: *Recorder, view: gpu.TextureView, color: gpu.Color) Error!gpu.RenderPass {
        const atts = [_]gpu.RenderPassColorAttachment{.clear(view, color)};
        return self.enc.beginRenderPass(.{ .color_attachments = &atts });
    }

    fn shader(self: *Recorder, code: gpu.ShaderCode) Error!gpu.ShaderModule {
        return self.device.createShaderModule(.{ .code = code });
    }

    fn pipeline(self: *Recorder, module: gpu.ShaderModule, o: PipeOptions) Error!gpu.RenderPipeline {
        const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm, .blend = o.blend, .write_mask = o.write_mask }};
        return self.device.createRenderPipeline(.{
            .layout = o.layout,
            .vertex = .{ .module = module, .entry_point = "vs" },
            .fragment = .{ .module = module, .entry_point = o.fs, .targets = &targets },
            .depth_stencil = o.depth_stencil,
            .sample_count = o.sample_count,
        });
    }

    fn mappedBuffer(self: *Recorder, size: u64, usage: gpu.BufferUsage) Error!gpu.Buffer {
        return self.device.createBuffer(.{ .size = size, .usage = usage, .mapped_at_creation = true });
    }
};

const PipeOptions = struct {
    fs: []const u8 = "fs",
    blend: ?*const gpu.BlendState = null,
    write_mask: gpu.ColorWriteMask = gpu.ColorWriteMask.all,
    layout: ?gpu.PipelineLayout = null,
    depth_stencil: ?gpu.DepthStencilState = null,
    sample_count: u32 = 1,
};

/// Readback of one rendered scene. The caller maps `readback` (all of `scene.byteSize()`), reads or compares the pixels,
/// unmaps and calls `deinit`.
pub const Rendered = struct {
    scene: *const Scene,
    readback: gpu.Buffer,

    /// Releases the readback buffer.
    pub fn deinit(self: Rendered) void {
        self.readback.deinit();
    }
};

/// The features the `native` scene's tiles use when the device has them; a target asks for them as optional features. Each
/// tile renders the same pixels without its feature (docs/design/native-features.md, "Testing").
pub const optional_features = [_]gpu.Feature{ .texture_formats_tier1, .immediates, .indirect_first_instance, .multi_draw_indirect, .multi_draw_indirect_count, .binding_arrays, .depth_clip_control, .clip_distances, .dual_source_blending, .subgroups, .shader_int64 };

/// Records every tile of `scene` into one command buffer, submits it and returns the readback buffer (not yet mapped).
pub fn render(device: gpu.Device, queue: gpu.Queue, scene: *const Scene) Error!Rendered {
    return renderWith(device, queue, scene, true);
}

/// As `render`; with `use_features` false a tile draws through its fallback even when the device has its feature, which is how
/// a test shows the two paths equal on one device.
pub fn renderWith(device: gpu.Device, queue: gpu.Queue, scene: *const Scene, use_features: bool) Error!Rendered {
    const readback = try device.createBuffer(.{ .size = scene.byteSize(), .usage = .{ .map_read = true, .copy_dst = true } });
    errdefer readback.deinit();
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    for (scene.tiles, 0..) |tile, i| {
        var rec: Recorder = .{ .device = device, .queue = queue, .enc = enc, .dst = readback, .cell_x = @intCast(i % cols), .cell_y = @intCast(i / cols), .use_features = use_features };
        try tile.record(&rec);
    }
    const cb = try enc.finish();
    defer cb.deinit();
    queue.submit(&.{cb});
    return .{ .scene = scene, .readback = readback };
}

// ---------------------------------------------------------------- comparator

/// Outcome of comparing one tile.
pub const Result = struct {
    /// Largest per-channel difference over the tile.
    max_diff: u8 = 0,
    /// Pixels whose largest channel difference exceeds `Tol.max_diff`.
    outliers: u32 = 0,
    /// First such pixel within the tile (valid when `outliers > 0`).
    x: u32 = 0,
    y: u32 = 0,
    /// Worst difference seen at that first outlier pixel's channels, as `got` and `want` of the channel that differs most.
    got: u8 = 0,
    want: u8 = 0,

    /// Whether the tile is within `tol`.
    pub fn within(self: Result, tol: Tol) bool {
        return self.outliers <= tol.max_outliers;
    }
};

/// Compares tile `index` of two scene images (both `row_bytes` wide, RGBA8) under `tol`.
pub fn compareTile(got: []const u8, want: []const u8, index: usize, tol: Tol) Result {
    const x0 = (index % cols) * tile_px;
    const y0 = (index / cols) * tile_px;
    var r: Result = .{};
    for (0..tile_px) |y| {
        for (0..tile_px) |x| {
            const at = (y0 + y) * row_bytes + (x0 + x) * 4;
            var worst: u8 = 0;
            var g: u8 = 0;
            var w: u8 = 0;
            for (0..4) |ch| {
                const a = got[at + ch];
                const b = want[at + ch];
                const d = if (a > b) a - b else b - a;
                if (d > worst) {
                    worst = d;
                    g = a;
                    w = b;
                }
            }
            r.max_diff = @max(r.max_diff, worst);
            if (worst > tol.max_diff) {
                if (r.outliers == 0) r = .{ .max_diff = r.max_diff, .outliers = 0, .x = @intCast(x), .y = @intCast(y), .got = g, .want = w };
                r.outliers += 1;
            }
        }
    }
    return r;
}

/// Human-readable detail of a failed tile for logs, e.g. `max diff 40, 12 pixels over 1, first at (3,4): got 200 want 160`.
pub fn describe(buf: []u8, r: Result, tol: Tol) []const u8 {
    return std.fmt.bufPrint(buf, "max diff {d}, {d} pixels over {d} (allowed {d}), first at ({d},{d}): got {d} want {d}", .{ r.max_diff, r.outliers, tol.max_diff, tol.max_outliers, r.x, r.y, r.got, r.want }) catch buf[0..0];
}

/// One tile's verdict as the line every target logs: `acid <scene>/<tile>: OK` or `acid <scene>/<tile>: FAILED (<detail>)`.
pub const Report = struct { ok: bool, text: []const u8 };

/// Compares tile `index` of `scene` between `got` and `want` images and formats the line for `buf` (256 bytes is plenty).
pub fn reportTile(buf: []u8, scene: *const Scene, index: usize, got: []const u8, want: []const u8) Report {
    const tile = scene.tiles[index];
    const r = compareTile(got, want, index, tile.tol);
    if (r.within(tile.tol)) return .{ .ok = true, .text = std.fmt.bufPrint(buf, "acid {s}/{s}: OK", .{ scene.name, tile.name }) catch buf[0..0] };
    var detail: [160]u8 = undefined;
    return .{ .ok = false, .text = std.fmt.bufPrint(buf, "acid {s}/{s}: FAILED ({s})", .{ scene.name, tile.name, describe(&detail, r, tile.tol) }) catch buf[0..0] };
}

// ---------------------------------------------------------------- core scene

/// Whole-tile clear to a colour whose channels are exact in unorm8.
fn clearTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const v = try t.createView(.{});
    defer v.deinit();
    const pass = try r.clearPass(v, .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 0.8 });
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// Mapped-at-creation buffer (written through the mapped range) copied into a texture at a non-zero buffer offset.
fn bufferToTextureTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const offset = 256;
    const buf = try r.mappedBuffer(offset + 256 * tile_px, .{ .copy_src = true });
    defer buf.deinit();
    const bytes = buf.mappedRangeMut(u8, 0, offset + 256 * tile_px) orelse return error.MapFailed;
    @memset(bytes, 0xAA);
    for (0..tile_px) |y| {
        for (0..tile_px) |x| bytes[offset + y * 256 + x * 4 ..][0..4].* = .{ @intCast(x * 8), @intCast(y * 8), @intCast((x + y) * 4), 255 };
    }
    buf.unmap();
    r.enc.copyBufferToTexture(buf, .{ .offset = offset, .bytes_per_row = 256, .rows_per_image = tile_px }, .{ .texture = t }, .{ .width = tile_px, .height = tile_px });
    r.emit(t);
}

/// `Queue.writeTexture` with rows that are not 256-aligned, then a texture-to-texture copy to an offset inside a cleared tile.
fn writeTextureTile(r: *Recorder) Error!void {
    const w = 5;
    const h = 3;
    const src = try r.device.createTexture(.{ .size = .{ .width = w, .height = h }, .format = .rgba8_unorm, .usage = .{ .copy_dst = true, .copy_src = true } });
    defer src.deinit();
    var px: [w * h * 4]u8 = undefined;
    for (&px, 0..) |*b, i| b.* = @truncate(i * 5 + 1);
    r.queue.writeTexture(.{ .texture = src }, &px, .{ .bytes_per_row = w * 4, .rows_per_image = h }, .{ .width = w, .height = h });

    const t = try r.target();
    defer t.deinit();
    const v = try t.createView(.{});
    defer v.deinit();
    const pass = try r.clearPass(v, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.end();
    pass.deinit();
    r.enc.copyTextureToTexture(.{ .texture = src }, .{ .texture = t, .origin = .{ .x = 11, .y = 13 } }, .{ .width = w, .height = h });
    r.emit(t);
}

/// Mapped-at-creation storage buffer, compute doubles every word, the result is copied into the tile. Each byte stays below
/// 128 before doubling, so no carries cross channels and the packed words are exactly the pixels.
fn computeTile(r: *Recorder) Error!void {
    const words = 64 * tile_px;
    const size = words * 4;
    const buf = try r.mappedBuffer(size, .{ .storage = true, .copy_src = true });
    defer buf.deinit();
    const data = buf.mappedRangeMut(u32, 0, words) orelse return error.MapFailed;
    for (0..tile_px) |y| {
        for (0..64) |x| data[y * 64 + x] = @as(u32, @intCast(x * 2 % 128)) | @as(u32, @intCast(y * 2)) << 8 | @as(u32, @intCast(x ^ y)) << 16 | 100 << 24;
    }
    buf.unmap();

    const module = try r.shader(wgz_shaders.acid_compute);
    defer module.deinit();
    const pipe = try r.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
    defer pipe.deinit();
    const layout = pipe.bindGroupLayout(0);
    defer layout.deinit();
    const bg = try r.device.createBindGroup(.{ .layout = layout, .entries = &.{gpu.BindGroupEntry.bufferEntry(0, buf, 0, size)} });
    defer bg.deinit();
    const pass = try r.enc.beginComputePass(.{});
    pass.setPipeline(pipe);
    pass.setBindGroup(0, bg);
    pass.dispatchWorkgroups(words / 64, 1, 1);
    pass.end();
    pass.deinit();

    const t = try r.target();
    defer t.deinit();
    r.enc.copyBufferToTexture(buf, .{ .bytes_per_row = 256, .rows_per_image = tile_px }, .{ .texture = t }, .{ .width = tile_px, .height = tile_px });
    r.emit(t);
}

fn depthPipeline(r: *Recorder, module: gpu.ShaderModule, ds: gpu.DepthStencilState, samples: u32) Error!gpu.RenderPipeline {
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    return r.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs2" },
        .fragment = .{ .module = module, .entry_point = "fs2", .targets = &targets },
        .depth_stencil = ds,
        .sample_count = samples,
    });
}

/// Near red triangle (z 0.3) and far blue one (z 0.7) into 4x MSAA colour + depth32float, resolved into the tile.
fn msaaTile(r: *Recorder) Error!void {
    const size: gpu.Extent3D = .{ .width = tile_px, .height = tile_px };
    const color = try r.device.createTexture(.{ .size = size, .format = .rgba8_unorm, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer color.deinit();
    const color_view = try color.createView(.{});
    defer color_view.deinit();
    const depth = try r.device.createTexture(.{ .size = size, .format = .depth32_float, .usage = .{ .render_attachment = true }, .sample_count = 4 });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const resolved = try r.target();
    defer resolved.deinit();
    const resolve_view = try resolved.createView(.{});
    defer resolve_view.deinit();

    const module = try r.shader(wgz_shaders.acid_depth_near);
    defer module.deinit();
    const pipe = try depthPipeline(r, module, .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .less }, 4);
    defer pipe.deinit();

    var attachment = gpu.RenderPassColorAttachment.clear(color_view, .{ .a = 1 });
    attachment.resolve_target = resolve_view.handle;
    attachment.store_op = .discard;
    const attachments = [_]gpu.RenderPassColorAttachment{attachment};
    const pass = try r.enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = .{ .view = depth_view, .depth_store_op = .discard } });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    r.emit(resolved);
}

/// Depth cleared to 0 with compare `greater`: the nearer (larger z) triangle must survive the later, farther one.
fn reversedZTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const depth = try r.device.createTexture(.{ .size = .{ .width = tile_px, .height = tile_px }, .format = .depth32_float, .usage = .{ .render_attachment = true } });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const module = try r.shader(wgz_shaders.acid_depth_far);
    defer module.deinit();
    const pipe = try depthPipeline(r, module, .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .greater }, 1);
    defer pipe.deinit();

    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
    const pass = try r.enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = .{ .view = depth_view, .depth_clear_value = 0.0, .depth_store_op = .discard } });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// Draw 1 (always, replace, reference 1, no colour) marks the lower-left half; draw 2 (equal 1) colours only inside it.
fn stencilTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const ds = try r.device.createTexture(.{ .size = .{ .width = tile_px, .height = tile_px }, .format = .depth24_plus_stencil8, .usage = .{ .render_attachment = true } });
    defer ds.deinit();
    const ds_view = try ds.createView(.{});
    defer ds_view.deinit();
    const module = try r.shader(wgz_shaders.acid_stencil);
    defer module.deinit();
    const mark: gpu.StencilFaceState = .{ .pass_op = .replace };
    const test_eq: gpu.StencilFaceState = .{ .compare = .equal };
    const mask_targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm, .write_mask = .{} }};
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const mask_pipe = try r.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs2" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &mask_targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = mark, .stencil_back = mark },
    });
    defer mask_pipe.deinit();
    const read_pipe = try r.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs2" },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth24_plus_stencil8, .stencil_front = test_eq, .stencil_back = test_eq },
    });
    defer read_pipe.deinit();

    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .a = 1 })};
    const pass = try r.enc.beginRenderPass(.{
        .color_attachments = &attachments,
        .depth_stencil = .{ .view = ds_view, .depth_store_op = .discard, .stencil_load_op = .clear, .stencil_store_op = .discard },
    });
    pass.setStencilReference(1);
    pass.setPipeline(mask_pipe);
    pass.draw(3, 1, 0, 0);
    pass.setPipeline(read_pipe);
    pass.draw(3, 1, 0, 1);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// A full-tile draw clipped by a scissor rectangle; pixel-aligned, so exact.
fn scissorTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(wgz_shaders.acid_flat);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const pass = try r.clearPass(view, .{ .b = 0.4, .a = 1 });
    pass.setPipeline(pipe);
    pass.setScissorRect(6, 4, 20, 12);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// One pixel of each 2x2 quad discards, and the other three take `fwidth` across the whole quad: WGSL's `discard` makes the
/// invocation a helper, which goes on computing. The port's Vulkan 1.1 path has no demote and kills the invocation only once
/// the fragment shader has run (`spirv.Options.vulkan_1_1`), so its derivatives are WGSL's and the tile is bitwise the
/// reference. `OpKill` where the `discard` is would leave the quad's derivatives undefined.
fn discardTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(wgz_shaders.acid_discard);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const pass = try r.clearPass(view, .{ .b = 0.4, .a = 1 });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

// ---------------------------------------------------------------- blend scene

/// Draws a vertical-gradient destination, then a horizontal-gradient source with alpha under `state`.
fn blendTile(comptime state: gpu.BlendState) *const fn (*Recorder) Error!void {
    return struct {
        fn record(r: *Recorder) Error!void {
            const t = try r.target();
            defer t.deinit();
            const view = try t.createView(.{});
            defer view.deinit();
            const module = try r.shader(wgz_shaders.acid_blend);
            defer module.deinit();
            const dst_pipe = try r.pipeline(module, .{ .fs = "fs_dst" });
            defer dst_pipe.deinit();
            const src_pipe = try r.pipeline(module, .{ .fs = "fs_src", .blend = &state });
            defer src_pipe.deinit();
            const pass = try r.clearPass(view, .{});
            pass.setPipeline(dst_pipe);
            pass.draw(3, 1, 0, 0);
            pass.setPipeline(src_pipe);
            pass.draw(3, 1, 0, 0);
            pass.end();
            pass.deinit();
            r.emit(t);
        }
    }.record;
}

const blend_tol: Tol = .{ .max_diff = 1, .reason = "blend factor multiplies on unorm8 round differently per implementation (SwiftShader is 1 off where the others agree)" };

// ---------------------------------------------------------------- formats scene

fn f16bits(x: f32) u16 {
    const h: f16 = @floatCast(x);
    return @bitCast(h);
}

/// A small `format` texture written with `Queue.writeTexture` and a view of it.
const Sampled = struct {
    tex: gpu.Texture,
    view: gpu.TextureView,

    fn init(r: *Recorder, format: gpu.TextureFormat, size: u32, data: []const u8, bytes_per_row: u32) Error!Sampled {
        const tex = try r.device.createTexture(.{
            .size = .{ .width = size, .height = size },
            .format = format,
            .usage = .{ .copy_dst = true, .texture_binding = true },
        });
        errdefer tex.deinit();
        r.queue.writeTexture(.{ .texture = tex }, data, .{ .bytes_per_row = bytes_per_row, .rows_per_image = size }, .{ .width = size, .height = size });
        return .{ .tex = tex, .view = try tex.createView(.{}) };
    }

    fn deinit(self: Sampled) void {
        self.view.deinit();
        self.tex.deinit();
    }
};

/// Draws one full-tile pass sampling `texture` (and `samplers`) with `code`; `layout` null = the pipeline's own.
fn drawSampled(r: *Recorder, code: gpu.ShaderCode, view: gpu.TextureView, samplers: []const gpu.SamplerDescriptor, explicit_layout: bool) Error!void {
    const t = try r.target();
    defer t.deinit();
    const tv = try t.createView(.{});
    defer tv.deinit();
    const module = try r.shader(code);
    defer module.deinit();

    var bgl: ?gpu.BindGroupLayout = null;
    var pl: ?gpu.PipelineLayout = null;
    defer if (pl) |p| p.deinit();
    defer if (bgl) |b| b.deinit();
    if (explicit_layout) {
        // An unfilterable format needs a layout that says so; the shader's own would ask for a filterable float.
        bgl = try r.device.createBindGroupLayout(.{ .entries = &.{gpu.BindGroupLayoutEntry.sampledTexture(0, .{ .fragment = true }, .unfilterable_float, .@"2d")} });
        pl = try r.device.createPipelineLayout(.{ .bind_group_layouts = &.{bgl.?} });
    }
    const pipe = try r.pipeline(module, .{ .layout = pl });
    defer pipe.deinit();
    const auto = pipe.bindGroupLayout(0);
    defer auto.deinit();

    var entries: [4]gpu.BindGroupEntry = undefined;
    var made: [3]gpu.Sampler = undefined;
    entries[0] = gpu.BindGroupEntry.view(0, view);
    var n: usize = 1;
    defer for (made[0 .. n - 1]) |s| s.deinit();
    for (samplers) |d| {
        made[n - 1] = try r.device.createSampler(d);
        entries[n] = gpu.BindGroupEntry.samplerEntry(@intCast(n), made[n - 1]);
        n += 1;
    }
    const bg = try r.device.createBindGroup(.{ .layout = bgl orelse auto, .entries = entries[0..n] });
    defer bg.deinit();

    const pass = try r.clearPass(tv, .{ .a = 1 });
    pass.setPipeline(pipe);
    pass.setBindGroup(0, bg);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

const nearest: gpu.SamplerDescriptor = .{};

/// 8x8 r8unorm magnified 4x with nearest sampling.
fn r8Tile(r: *Recorder) Error!void {
    var px: [64]u8 = undefined;
    for (&px, 0..) |*b, i| b.* = @truncate(i * 31 + i / 8 * 17);
    const s = try Sampled.init(r, .r8_unorm, 8, &px, 8);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_sample, s.view, &.{nearest}, false);
}

/// 8x8 r8unorm, `(x * 31 + y * 17) mod 256` / 255: written by a compute shader as a storage texture with `texture-formats-tier1`,
/// uploaded without it; either way sampled like `r8Tile`, so the two paths draw the same pixels.
fn r8StorageTile(r: *Recorder) Error!void {
    const size = 8;
    const tier1 = r.has(.texture_formats_tier1);
    const tex = try r.device.createTexture(.{
        .size = .{ .width = size, .height = size },
        .format = .r8_unorm,
        .usage = .{ .copy_dst = true, .texture_binding = true, .storage_binding = tier1 },
    });
    defer tex.deinit();
    const view = try tex.createView(.{});
    defer view.deinit();
    if (tier1) {
        const module = try r.shader(wgz_shaders.acid_r8_storage);
        defer module.deinit();
        const pipe = try r.device.createComputePipeline(.{ .module = module, .entry_point = "main" });
        defer pipe.deinit();
        const layout = pipe.bindGroupLayout(0);
        defer layout.deinit();
        const bg = try r.device.createBindGroup(.{ .layout = layout, .entries = &.{gpu.BindGroupEntry.view(0, view)} });
        defer bg.deinit();
        const pass = try r.enc.beginComputePass(.{});
        pass.setPipeline(pipe);
        pass.setBindGroup(0, bg);
        pass.dispatchWorkgroups(size / 4, size / 4, 1);
        pass.end();
        pass.deinit();
    } else {
        var px: [size * size]u8 = undefined;
        for (&px, 0..) |*b, i| b.* = @truncate((i % size) * 31 + (i / size) * 17);
        r.queue.writeTexture(.{ .texture = tex }, &px, .{ .bytes_per_row = size, .rows_per_image = size }, .{ .width = size, .height = size });
    }
    try drawSampled(r, wgz_shaders.acid_sample, view, &.{nearest}, false);
}

/// One quad and colour per draw (`Quad` of the shaders, 32 bytes): from immediates with `immediates`, from a uniform buffer bound
/// per draw without. The colours are exact in 8 bits, so the two paths draw the same pixels.
const quads = [4][8]f32{
    .{ -1.0, -1.0, 0.0, 0.0, 1.0, 0.2, 0.0, 1.0 },
    .{ 0.0, -1.0, 1.0, 0.0, 0.0, 0.6, 0.2, 1.0 },
    .{ -1.0, 0.0, 0.0, 1.0, 0.4, 0.0, 0.8, 1.0 },
    .{ -0.5, -0.5, 0.5, 0.5, 1.0, 1.0, 0.2, 1.0 },
};

fn immediatesTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const with = r.has(.immediates);
    const module = try r.shader(if (with) wgz_shaders.acid_quads_immediate else wgz_shaders.acid_quads_uniform);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    var buffers: [quads.len]?gpu.Buffer = @splat(null);
    var groups: [quads.len]?gpu.BindGroup = @splat(null);
    defer for (groups, buffers) |g, b| {
        if (g) |x| x.deinit();
        if (b) |x| x.deinit();
    };
    if (!with) {
        const bgl = pipe.bindGroupLayout(0);
        defer bgl.deinit();
        for (quads, &buffers, &groups) |q, *b, *g| {
            const buf = try r.mappedBuffer(@sizeOf(@TypeOf(q)), .{ .uniform = true });
            b.* = buf;
            @memcpy(buf.mappedRangeMut(f32, 0, q.len).?, &q);
            buf.unmap();
            g.* = try r.device.createBindGroup(.{ .layout = bgl, .entries = &.{.bufferEntry(0, buf, 0, gpu.whole_size)} });
        }
    }
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    for (quads, groups) |q, g| {
        if (with) pass.setImmediates(0, std.mem.asBytes(&q)) else pass.setBindGroup(0, g.?);
        pass.draw(6, 1, 0, 0);
    }
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// The draws of the indirect tile, of `acid_instanced_quads` (six vertices a quad, instance `k` quad `k`): quad 0, then quads 1
/// and 2 from first instance 1, then quad 3 indexed from first instance 3, over them. A draw's record is WebGPU's indirect
/// parameters.
const indirect_draws = [_][4]u32{ .{ 6, 1, 0, 0 }, .{ 6, 2, 0, 1 } };
const indirect_indexed = [5]u32{ 6, 1, 0, 0, 3 };

/// The quads of `immediatesTile` by instance: with `indirect_first_instance`, drawn with `drawIndirect` and `drawIndexedIndirect`
/// from one buffer (the plain draws with a nonzero first instance need the feature); without, the same draws made directly.
fn indirectTile(r: *Recorder) Error!void {
    try instancedQuads(r, if (r.has(.indirect_first_instance)) .indirect else .direct);
}

/// The quads of `indirectTile`: with `multi_draw_indirect_count` (and `indirect_first_instance`), the plain draws in one
/// `multiDrawIndirect` and the indexed one from a `multiDrawIndexedIndirectCount` of two records whose count says 1; without, the
/// same draws made directly.
fn multiDrawTile(r: *Recorder) Error!void {
    try instancedQuads(r, if (r.has(.multi_draw_indirect_count) and r.has(.indirect_first_instance)) .multi else .direct);
}

/// How `instancedQuads` makes its draws.
const QuadDraws = enum { direct, indirect, multi };

/// `indirect_draws` and `indirect_indexed` of `acid_instanced_quads` into a tile, made as `how` says.
fn instancedQuads(r: *Recorder, how: QuadDraws) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(wgz_shaders.acid_instanced_quads);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const indices = try r.mappedBuffer(6 * 4, .{ .index = true });
    defer indices.deinit();
    for (indices.mappedRangeMut(u32, 0, 6).?, 0..) |*x, i| x.* = @intCast(i);
    indices.unmap();
    // The plain records, the indexed one, a second indexed one a count of 1 leaves out, and that count.
    const record_bytes = @sizeOf(@TypeOf(indirect_draws));
    const indexed_bytes = @sizeOf(@TypeOf(indirect_indexed));
    const args = try r.mappedBuffer(record_bytes + 2 * indexed_bytes + 4, .{ .indirect = true });
    defer args.deinit();
    @memcpy(args.mappedRangeMut(u32, 0, 8).?, std.mem.bytesAsSlice(u32, std.mem.asBytes(&indirect_draws)));
    const tail = args.mappedRangeMut(u32, record_bytes, 11).?;
    @memcpy(tail[0..5], &indirect_indexed);
    tail[5..10].* = .{ 6, 4, 0, 0, 0 };
    tail[10] = 1;
    args.unmap();
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    pass.setIndexBuffer(indices, .uint32, 0, gpu.whole_size);
    const ix = indirect_indexed;
    switch (how) {
        .direct => {
            for (indirect_draws) |d| pass.draw(d[0], d[1], d[2], d[3]);
            pass.drawIndexed(ix[0], ix[1], ix[2], @bitCast(ix[3]), ix[4]);
        },
        .indirect => {
            for (0..indirect_draws.len) |k| pass.drawIndirect(args, k * 16);
            pass.drawIndexedIndirect(args, record_bytes);
        },
        .multi => {
            pass.multiDrawIndirect(args, 0, indirect_draws.len);
            pass.multiDrawIndexedIndirectCount(args, record_bytes, args, record_bytes + 2 * indexed_bytes, 2);
        },
    }
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// The colour of quad `k` of the binding arrays tile, exact in 8 bits.
fn gridColor(k: usize) [4]u8 {
    return .{ @intCast(k * 16), @intCast(255 - k * 16), @intCast(k * 37 % 256), 255 };
}

/// A 4x4 grid of quads, quad `k` the colour of a 1x1 texture of its own: with `binding_arrays`, the 16 textures in one binding
/// array and one draw of 16 instances, each quad's fragments reading texture `k` at its instance's index; without, 16 bind groups
/// and a draw each.
fn bindingArraysTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    var textures: [16]Sampled = undefined;
    var made: usize = 0;
    defer for (textures[0..made]) |s| s.deinit();
    for (&textures, 0..) |*s, k| {
        s.* = try Sampled.init(r, .rgba8_unorm, 1, &gridColor(k), 256);
        made += 1;
    }
    const with = r.has(.binding_arrays);
    const module = try r.shader(if (with) wgz_shaders.acid_grid_array else wgz_shaders.acid_grid_single);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const bgl = pipe.bindGroupLayout(0);
    defer bgl.deinit();
    var groups: [16]?gpu.BindGroup = @splat(null);
    defer for (groups) |g| if (g) |x| x.deinit();
    if (with) {
        var entries: [16]gpu.BindGroupEntry = undefined;
        for (&entries, textures, 0..) |*e, s, k| e.* = .view(@intCast(k), s.view);
        groups[0] = try r.device.createBindGroup(.{ .layout = bgl, .entries = &entries });
    } else for (&groups, textures) |*g, s| {
        g.* = try r.device.createBindGroup(.{ .layout = bgl, .entries = &.{.view(0, s.view)} });
    }
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    if (with) {
        pass.setBindGroup(0, groups[0].?);
        pass.draw(6, 16, 0, 0);
    } else for (groups, 0..) |g, k| {
        pass.setBindGroup(0, g.?);
        pass.draw(6, 1, 0, @intCast(k));
    }
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// A near triangle and a far one it partly hides, at depths -0.5 and 1.5 (outside the depth range): with `depth_clip_control` an
/// unclipped pipeline draws both at the depths it clamps them to (0 and 1, which the `less_equal` test against a cleared 1 passes);
/// without, the same triangles at those depths.
fn depthClipTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const depth = try r.device.createTexture(.{ .size = .{ .width = tile_px, .height = tile_px }, .format = .depth32_float, .usage = .{ .render_attachment = true } });
    defer depth.deinit();
    const depth_view = try depth.createView(.{});
    defer depth_view.deinit();
    const with = r.has(.depth_clip_control);
    const module = try r.shader(if (with) wgz_shaders.acid_depth_unclipped else wgz_shaders.acid_depth_clamped);
    defer module.deinit();
    const targets = [_]gpu.ColorTargetState{.{ .format = .rgba8_unorm }};
    const pipe = try r.device.createRenderPipeline(.{
        .vertex = .{ .module = module, .entry_point = "vs" },
        .primitive = .{ .unclipped_depth = with },
        .fragment = .{ .module = module, .entry_point = "fs", .targets = &targets },
        .depth_stencil = .{ .format = .depth32_float, .depth_write_enabled = true, .depth_compare = .less_equal },
    });
    defer pipe.deinit();
    const attachments = [_]gpu.RenderPassColorAttachment{.clear(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 })};
    const pass = try r.enc.beginRenderPass(.{ .color_attachments = &attachments, .depth_stencil = .{ .view = depth_view, .depth_store_op = .discard } });
    pass.setPipeline(pipe);
    pass.draw(3, 2, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// Two quads cut where x < -0.25 and where y > 0.5: with `clip_distances` by the rasterizer, without by a fragment shader that
/// discards where an interpolated distance is negative. Both cuts are on pixel edges, so the two agree on every pixel.
fn clipDistancesTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(if (r.has(.clip_distances)) wgz_shaders.acid_clip_distances else wgz_shaders.acid_clip_discard);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    pass.draw(6, 2, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// A fragment shader that writes the coordinates of its pixel's quad neighbours: with `subgroups` by the quad operations, without
/// from the pixel's own coordinates. Both are exact.
fn subgroupTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(if (r.has(.subgroups)) wgz_shaders.acid_subgroup_quad else wgz_shaders.acid_subgroup_fallback);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// A colour from a 64-bit integer of the pixel's coordinates: with `shader_int64` by `u64` arithmetic, without by 32-bit words with
/// carries. The two compute the same integer, so the tile is exact.
fn int64Tile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const module = try r.shader(if (r.has(.shader_int64)) wgz_shaders.acid_int64 else wgz_shaders.acid_int64_fallback);
    defer module.deinit();
    const pipe = try r.pipeline(module, .{});
    defer pipe.deinit();
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.2, .b = 0.2, .a = 1 });
    pass.setPipeline(pipe);
    pass.draw(3, 1, 0, 0);
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// A colour where a per-channel mask is set and the cleared target elsewhere: with `dual_source_blending` one draw whose second
/// source is the mask (one times the first source plus the target times one minus the second); without, two draws, the target
/// times one minus the mask, then plus the masked colour. The mask is 0 or 1, so both are exact.
fn dualSourceTile(r: *Recorder) Error!void {
    const t = try r.target();
    defer t.deinit();
    const view = try t.createView(.{});
    defer view.deinit();
    const with = r.has(.dual_source_blending);
    const module = try r.shader(if (with) wgz_shaders.acid_dual_source else wgz_shaders.acid_dual_two_draws);
    defer module.deinit();
    const dual: gpu.BlendState = .{
        .color = .{ .src_factor = .one, .dst_factor = .one_minus_src1 },
        .alpha = .{ .src_factor = .one, .dst_factor = .one_minus_src1_alpha },
    };
    const keep: gpu.BlendState = .{ .color = .{ .src_factor = .zero, .dst_factor = .src }, .alpha = .{ .src_factor = .zero, .dst_factor = .src_alpha } };
    const add: gpu.BlendState = .{ .color = .{ .src_factor = .one, .dst_factor = .one }, .alpha = .{ .src_factor = .one, .dst_factor = .one } };
    const first = try r.pipeline(module, if (with) .{ .blend = &dual } else .{ .fs = "fs_keep", .blend = &keep });
    defer first.deinit();
    const second: ?gpu.RenderPipeline = if (with) null else try r.pipeline(module, .{ .fs = "fs_add", .blend = &add });
    defer if (second) |p| p.deinit();
    const pass = try r.clearPass(view, .{ .r = 0.2, .g = 0.4, .b = 0.6, .a = 1 });
    pass.setPipeline(first);
    pass.draw(3, 1, 0, 0);
    if (second) |p| {
        pass.setPipeline(p);
        pass.draw(3, 1, 0, 0);
    }
    pass.end();
    pass.deinit();
    r.emit(t);
}

/// 4x4 rgba8unorm-srgb: sampling decodes to linear.
fn srgbTile(r: *Recorder) Error!void {
    var px: [64]u8 = undefined;
    for (&px, 0..) |*b, i| b.* = if (i % 4 == 3) 255 else @truncate(i * 13 + 20);
    const s = try Sampled.init(r, .rgba8_unorm_srgb, 4, &px, 16);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_sample, s.view, &.{nearest}, false);
}

/// 4x4 rgba16float with values that are not exactly representable in half precision.
fn rgba16fTile(r: *Recorder) Error!void {
    var px: [16 * 4]u16 = undefined;
    for (0..16) |i| {
        const f: f32 = @floatFromInt(i);
        px[i * 4 + 0] = f16bits(f / 15.0);
        px[i * 4 + 1] = f16bits(1.0 - f / 15.0);
        px[i * 4 + 2] = f16bits(0.2 + f * 0.01);
        px[i * 4 + 3] = f16bits(1.0);
    }
    const s = try Sampled.init(r, .rgba16_float, 4, std.mem.sliceAsBytes(&px), 32);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_sample, s.view, &.{nearest}, false);
}

/// 8x8 r32float read with textureLoad through an unfilterable layout.
fn r32fTile(r: *Recorder) Error!void {
    var px: [64]f32 = undefined;
    for (&px, 0..) |*v, i| v.* = @as(f32, @floatFromInt(i)) / 63.0;
    const s = try Sampled.init(r, .r32_float, 8, std.mem.sliceAsBytes(&px), 32);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_load, s.view, &.{}, true);
}

/// 4x4 rgb10a2unorm (10-bit channels, 2-bit alpha).
fn rgb10a2Tile(r: *Recorder) Error!void {
    var px: [16]u32 = undefined;
    for (&px, 0..) |*v, i| {
        const f: u32 = @intCast(i);
        v.* = (f * 68) | (1023 - f * 68) << 10 | (300 + f * 20) << 20 | 3 << 30;
    }
    const s = try Sampled.init(r, .rgb10_a2_unorm, 4, std.mem.sliceAsBytes(&px), 16);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_sample, s.view, &.{nearest}, false);
}

fn colorTexture4(r: *Recorder) Error!Sampled {
    var px: [64]u8 = undefined;
    for (0..16) |i| {
        const on = (i % 4 + i / 4) % 2 == 0;
        px[i * 4 ..][0..4].* = if (on) .{ 230, @intCast(i * 15), 40, 255 } else .{ 30, 60, @intCast(100 + i * 9), 255 };
    }
    return Sampled.init(r, .rgba8_unorm, 4, &px, 16);
}

/// 4x4 rgba8 magnified with a bilinear sampler (edges clamp).
fn linearTile(r: *Recorder) Error!void {
    const s = try colorTexture4(r);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_sample, s.view, &.{.{ .mag_filter = .linear, .min_filter = .linear }}, false);
}

/// 4x4 rgba8 sampled over 3 repeats: left half with `repeat`, right half with `mirror_repeat`, nearest.
fn addressTile(r: *Recorder) Error!void {
    const s = try colorTexture4(r);
    defer s.deinit();
    try drawSampled(r, wgz_shaders.acid_address, s.view, &.{ .{ .address_mode_u = .repeat, .address_mode_v = .repeat }, .{ .address_mode_u = .mirror_repeat, .address_mode_v = .mirror_repeat } }, false);
}

/// 8x8 texture with four mip levels, each a different flat colour, sampled at explicit LODs 0..3 across the tile.
fn mipTile(r: *Recorder) Error!void {
    const tex = try r.device.createTexture(.{ .size = .{ .width = 8, .height = 8 }, .format = .rgba8_unorm, .usage = .{ .copy_dst = true, .texture_binding = true }, .mip_level_count = 4 });
    defer tex.deinit();
    const colors = [4][4]u8{ .{ 255, 0, 0, 255 }, .{ 0, 255, 0, 255 }, .{ 0, 0, 255, 255 }, .{ 255, 255, 0, 255 } };
    for (colors, 0..) |c, level| {
        const size: u32 = @as(u32, 8) >> @intCast(level);
        var px: [64 * 4]u8 = undefined;
        for (0..size * size) |i| px[i * 4 ..][0..4].* = c;
        r.queue.writeTexture(.{ .texture = tex, .mip_level = @intCast(level) }, px[0 .. size * size * 4], .{ .bytes_per_row = size * 4, .rows_per_image = size }, .{ .width = size, .height = size });
    }
    const view = try tex.createView(.{});
    defer view.deinit();
    try drawSampled(r, wgz_shaders.acid_mip, view, &.{.{ .mipmap_filter = .nearest }}, false);
}

// ---------------------------------------------------------------- scenes

const additive: gpu.BlendState = .{ .color = .{ .src_factor = .one, .dst_factor = .one }, .alpha = .{ .src_factor = .one, .dst_factor = .one } };
const premultiplied: gpu.BlendState = .{ .color = .{ .src_factor = .one, .dst_factor = .one_minus_src_alpha }, .alpha = .{ .src_factor = .one, .dst_factor = .one_minus_src_alpha } };
const multiply: gpu.BlendState = .{ .color = .{ .src_factor = .dst, .dst_factor = .zero }, .alpha = .{ .src_factor = .dst_alpha, .dst_factor = .zero } };
const subtract: gpu.BlendState = .{ .color = .{ .operation = .subtract, .src_factor = .src_alpha, .dst_factor = .one }, .alpha = .{ .src_factor = .one, .dst_factor = .one } };
const reverse_subtract: gpu.BlendState = .{ .color = .{ .operation = .reverse_subtract, .src_factor = .src_alpha, .dst_factor = .one }, .alpha = .{ .src_factor = .one, .dst_factor = .one } };
const min_blend: gpu.BlendState = .{ .color = .{ .operation = .min, .src_factor = .one, .dst_factor = .one }, .alpha = .{ .operation = .min, .src_factor = .one, .dst_factor = .one } };
const max_blend: gpu.BlendState = .{ .color = .{ .operation = .max, .src_factor = .one, .dst_factor = .one }, .alpha = .{ .operation = .max, .src_factor = .one, .dst_factor = .one } };

/// The scenes, in the order targets render them. Names are stable: they are the keys of the checked-in references and of
/// the `acid <scene>/<tile>` lines the web demo logs.
pub const scenes = [_]Scene{
    .{ .name = "core", .tiles = &.{
        .{ .name = "clear", .record = clearTile },
        .{ .name = "buffer_to_texture", .record = bufferToTextureTile },
        .{ .name = "write_texture", .record = writeTextureTile },
        .{ .name = "compute", .record = computeTile },
        .{ .name = "msaa", .record = msaaTile, .tol = .{ .max_diff = 1, .reason = "the resolve averages four samples, which rounds differently per implementation (SwiftShader is 1 high)" } },
        .{ .name = "reversed_z", .record = reversedZTile },
        .{ .name = "stencil", .record = stencilTile },
        .{ .name = "scissor", .record = scissorTile },
        .{ .name = "discard_derivatives", .record = discardTile },
    } },
    .{ .name = "blend", .tiles = &.{
        .{ .name = "alpha", .record = blendTile(gpu.BlendState.alpha_blending), .tol = blend_tol },
        .{ .name = "premultiplied", .record = blendTile(premultiplied), .tol = blend_tol },
        .{ .name = "additive", .record = blendTile(additive) },
        .{ .name = "multiply", .record = blendTile(multiply), .tol = blend_tol },
        .{ .name = "subtract", .record = blendTile(subtract), .tol = blend_tol },
        .{ .name = "reverse_subtract", .record = blendTile(reverse_subtract), .tol = blend_tol },
        .{ .name = "min", .record = blendTile(min_blend) },
        .{ .name = "max", .record = blendTile(max_blend) },
    } },
    .{ .name = "formats", .tiles = &.{
        .{ .name = "r8unorm", .record = r8Tile },
        .{ .name = "rgba8_srgb", .record = srgbTile, .tol = .{ .max_diff = 1, .reason = "sRGB decode is a table on some GPUs and the formula on others" } },
        .{ .name = "rgba16float", .record = rgba16fTile },
        .{ .name = "r32float_load", .record = r32fTile },
        .{ .name = "rgb10a2unorm", .record = rgb10a2Tile, .tol = .{ .max_diff = 1, .reason = "10-bit channels convert to unorm8 with implementation-specific rounding" } },
        .{ .name = "linear", .record = linearTile, .tol = .{ .max_diff = 1, .reason = "bilinear weights are fixed point of implementation-specific precision" } },
        .{ .name = "address_modes", .record = addressTile },
        .{ .name = "mip_levels", .record = mipTile },
    } },
    // One tile per feature, each drawing the same pixels with its feature and without (`optional_features`).
    .{ .name = "native", .tiles = &.{
        .{ .name = "r8_storage", .record = r8StorageTile },
        .{ .name = "immediates", .record = immediatesTile },
        .{ .name = "indirect", .record = indirectTile },
        .{ .name = "multi_draw", .record = multiDrawTile },
        .{ .name = "binding_arrays", .record = bindingArraysTile },
        .{ .name = "depth_clip_control", .record = depthClipTile },
        .{ .name = "clip_distances", .record = clipDistancesTile },
        .{ .name = "dual_source_blending", .record = dualSourceTile },
        .{ .name = "subgroups", .record = subgroupTile },
        .{ .name = "int64", .record = int64Tile },
    } },
};

/// The checked-in reference image of `scene` (a PNG, `png.decode` it), embedded so tests and the web demo need no files.
pub fn reference(scene: *const Scene) []const u8 {
    const embedded = comptime blk: {
        var all: [scenes.len][]const u8 = undefined;
        for (scenes, 0..) |s, i| all[i] = @embedFile("acid/ref/" ++ s.name ++ ".png");
        break :blk all;
    };
    return embedded[(@intFromPtr(scene) - @intFromPtr(&scenes)) / @sizeOf(Scene)];
}

/// Decodes the reference of `scene` into `out` (`scene.byteSize()` bytes or more, `row_bytes` per row).
pub fn loadReference(scene: *const Scene, out: []u8) !png.Info {
    return png.decode(reference(scene), out);
}

test "every non-zero tolerance states its reason and every scene fits the grid" {
    for (scenes) |s| {
        try std.testing.expect(s.rows() <= max_rows);
        for (s.tiles) |t| {
            if (t.tol.max_diff != 0 or t.tol.max_outliers != 0) try std.testing.expect(t.tol.reason.len > 0);
        }
    }
}

test "compareTile: exact, within tolerance, outliers and first pixel" {
    var a: [max_image_bytes]u8 = @splat(10);
    var b: [max_image_bytes]u8 = @splat(10);
    const exact = compareTile(&a, &b, 5, .{});
    try std.testing.expectEqual(@as(u8, 0), exact.max_diff);
    try std.testing.expect(exact.within(.{}));

    // Tile 5 is column 1, row 1: pixel (3,4) of it sits at image (35, 36).
    const at = 36 * row_bytes + 35 * 4;
    a[at + 2] = 14;
    const small = compareTile(&a, &b, 5, .{});
    try std.testing.expectEqual(@as(u8, 4), small.max_diff);
    try std.testing.expectEqual(@as(u32, 1), small.outliers);
    try std.testing.expectEqual(@as(u32, 3), small.x);
    try std.testing.expectEqual(@as(u32, 4), small.y);
    try std.testing.expectEqual(@as(u8, 14), small.got);
    try std.testing.expectEqual(@as(u8, 10), small.want);
    try std.testing.expect(!small.within(.{}));
    const loose: Tol = .{ .max_diff = 4, .reason = "t" };
    try std.testing.expect(compareTile(&a, &b, 5, loose).within(loose));
    const few: Tol = .{ .max_outliers = 1, .reason = "t" };
    try std.testing.expect(compareTile(&a, &b, 5, few).within(few));
    // The same difference in a neighbouring tile is not seen.
    try std.testing.expectEqual(@as(u8, 0), compareTile(&a, &b, 4, .{}).max_diff);

    // The worst channel is the one reported, whichever direction it differs.
    a[at + 0] = 3;
    const both = compareTile(&a, &b, 5, .{});
    try std.testing.expectEqual(@as(u8, 7), both.max_diff);
    try std.testing.expectEqual(@as(u8, 3), both.got);
    try std.testing.expectEqual(@as(u8, 10), both.want);

    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("max diff 7, 1 pixels over 0 (allowed 0), first at (3,4): got 3 want 10", describe(&buf, both, .{}));
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqual(@as(usize, 0), describe(&tiny, both, .{}).len);
}

test "reportTile names the tile and says OK or FAILED with the detail" {
    const scene = &scenes[1];
    var a: [max_image_bytes]u8 = @splat(0);
    const b: [max_image_bytes]u8 = @splat(0);
    var buf: [256]u8 = undefined;
    const ok = reportTile(&buf, scene, 2, &a, &b);
    try std.testing.expect(ok.ok);
    try std.testing.expectEqualStrings("acid blend/additive: OK", ok.text);
    a[64 * 4 + 4] = 9; // tile 2, pixel (1,0), red
    const bad = reportTile(&buf, scene, 2, &a, &b);
    try std.testing.expect(!bad.ok);
    try std.testing.expectEqualStrings("acid blend/additive: FAILED (max diff 9, 1 pixels over 0 (allowed 0), first at (1,0): got 9 want 0)", bad.text);
}

test "references are PNGs of the right size for their scene" {
    for (&scenes) |*s| {
        var out: [max_image_bytes]u8 = undefined;
        const info = try loadReference(s, &out);
        try std.testing.expectEqual(width, info.width);
        try std.testing.expectEqual(s.height(), info.height);
    }
}
