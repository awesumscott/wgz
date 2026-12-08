//! Records the command streams of finished command buffers into the backend's command buffers at submit time (under the device
//! lock, in submission order, so barriers are computed against the exact global state), and the copies and clears pending writes
//! make. It is the one walker of the command stream (`docs/design/d3d12-backend.md`, "Core and backends"): it keeps the trackers,
//! the lazy zero-init and what is bound, and calls `hal.Device`'s commands, with a render pass as a neutral `hal.PassDesc`.
const std = @import("std");
const builtin = @import("builtin");
const c = @import("c");
const hal = @import("hal.zig");
const state = @import("state.zig");
const encoder = @import("encoder.zig");
const device_mod = @import("device.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const pipeline_mod = @import("pipeline.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const query_mod = @import("query.zig");
const indirect = @import("indirect.zig");

const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;

const map_read: u64 = c.WGPUBufferUsage_MapRead;

/// Records a copy from a staging buffer (written by the host, so it needs no barrier) into `dst` in the pending-writes buffer.
/// Caller has called `Device.notePendingUseLocked(dst)`.
pub fn copyFromStaging(dev: *Device, cmd: hal.Commands, staging: *const hal.Buffer, dst: *Buffer, src_offset: u64, dst_offset: u64, size: u64) void {
    var batch: hal.Barriers(1) = .init(&dev.hal);
    batch.addBuffer(.copy_dst, dst.tracker.use(.copy_dst), &dst.hal.?);
    dev.hal.emitBarriers(cmd, &batch);
    dev.hal.copyBuffer(cmd, staging, src_offset, &dst.hal.?, dst_offset, size);
    if (dst.usage & map_read != 0) dev.pending.host_barrier = true;
}

/// The barrier for using `tex` as `usages` in one scope, added to `batch`; returns the state the scope's commands see. The first
/// use of a surface texture also takes its acquire semaphore in as a wait of the submission these commands go out in.
fn textureScope(dev: *const Device, batch: anytype, tex: *Texture, usages: state.TextureUsages) u32 {
    return textureScopeOn(dev, batch, tex, usages, null);
}

/// `textureScope`, for a scope whose reads, when it also writes the texture, are on the subresources `reads`.
fn textureScopeOn(dev: *const Device, batch: anytype, tex: *Texture, usages: state.TextureUsages, reads: ?state.Range) u32 {
    tex.useSurfaceLocked();
    const native = scopeState(dev, tex, usages);
    batch.addTexture(tex.tracker.useScopeOn(usages, native, reads), tex);
    return native;
}

/// The state a scope that uses `tex` as `usages` has it in.
fn scopeState(dev: *const Device, tex: *const Texture, usages: state.TextureUsages) u32 {
    return dev.hal.scopeState(&tex.hal.?, usages, tex.info.usage);
}

const copy_dst_only = state.TextureUsages.initMany(&.{.copy_dst});
const copy_src_only = state.TextureUsages.initMany(&.{.copy_src});
const present_only = state.TextureUsages.initMany(&.{.present});

/// Zero-fills the uninitialised subresources of `r` (marking them initialised) with clears in `cmd`, in the usage the backend
/// clears `tex` in (`hal.Device.clearUsage`), just before the barrier of the use that needs their contents. Does nothing for subresources already initialised. Caller holds the device mutex and `cmd`
/// is the next thing the queue runs for `tex`: the lazy-initialisation state is only meaningful in queue order.
pub fn ensureInit(dev: *Device, cmd: hal.Commands, tex: *Texture, r: Texture.SubRange) void {
    var runs: [16]Texture.Run = undefined;
    while (true) {
        const n = tex.takeUninitLocked(r, &runs);
        if (n == 0) return;
        var batch: hal.Barriers(1) = .init(&dev.hal);
        const native = textureScope(dev, &batch, tex, .initOne(dev.hal.clearUsage(tex)));
        dev.hal.emitBarriers(cmd, &batch);
        for (runs[0..n]) |run| dev.hal.clearTexture(cmd, tex, native, run);
        if (n < runs.len) return;
    }
}

/// Prepares the subresources a copy of `extent` at `region` writes: a copy that overwrites them whole just initialises them, a
/// partial one zero-fills the rest first.
pub fn prepareWrite(dev: *Device, cmd: hal.Commands, tex: *Texture, region: texture_mod.TexelRegion, extent: texture_mod.Triple) void {
    const range = texture_mod.copyRange(tex.info, region, extent);
    if (texture_mod.coversWhole(tex.info, region, extent)) return tex.setInitLocked(range, true);
    ensureInit(dev, cmd, tex, range);
}

/// Records a copy from a staging buffer into `tex` in the pending-writes buffer: `extent` at `region`, from rows of `row_texels`
/// texels and images of `image_rows` rows (zero meaning tightly packed). Caller has called `Device.notePendingTextureLocked(tex)`.
pub fn copyStagingToTexture(dev: *Device, cmd: hal.Commands, staging: *const hal.Buffer, tex: *Texture, region: texture_mod.TexelRegion, extent: texture_mod.Triple, row_texels: u32, image_rows: u32) void {
    prepareWrite(dev, cmd, tex, region, extent);
    var batch: hal.Barriers(1) = .init(&dev.hal);
    const native = textureScope(dev, &batch, tex, copy_dst_only);
    dev.hal.emitBarriers(cmd, &batch);
    dev.hal.copyBufferToTexture(cmd, staging, tex, native, .{ .region = region, .extent = extent, .offset = 0, .row_texels = row_texels, .image_rows = image_rows });
}

/// Records the end of a surface texture's frame: a frame nothing drew into is zero-filled first (the presentation engine must not
/// show whatever the image held), then the image goes to its present state. `can_clear` says whether the swapchain's images can be
/// cleared. Caller holds the device mutex; `serial` is the submission's.
pub fn present(dev: *Device, cmd: hal.Commands, tex: *Texture, can_clear: bool, serial: u64) void {
    if (can_clear) ensureInit(dev, cmd, tex, .{ .mip = 0, .layer = 0, .layers = 1, .aspect = .all });
    var batch: hal.Barriers(1) = .init(&dev.hal);
    _ = textureScope(dev, &batch, tex, present_only);
    dev.hal.emitBarriers(cmd, &batch);
    tex.last_use_serial = serial;
}

/// Makes the writes recorded so far visible to the host (for buffers the CPU maps to read after the submission completes).
pub fn hostBarrier(dev: *Device, cmd: hal.Commands) void {
    dev.hal.hostVisible(cmd);
}

/// The most distinct textures the draws of one pass bind: `RenderPassEncoder.setBindGroup` refuses more.
const max_bound_textures = bind_group_mod.max_bound_textures;

/// The most textures a pass touches: every color attachment, every resolve target, the depth-stencil attachment, and what is bound.
const max_pass_textures = 17 + max_bound_textures;

/// A texture and how a scope uses it, and the subresources its bound reads cover (the smallest range holding every view read).
const TextureUse = struct { tex: *Texture, usages: state.TextureUsages, reads: ?state.Range = null };

/// The smallest range holding `a` (if any) and `b`: one aspect when both are of it, else every aspect.
fn spanOf(a: ?state.Range, b: Texture.SubRange) state.Range {
    const r = a orelse return .{ .mip = b.mip, .mips = b.mips, .layer = b.layer, .layers = b.layers, .aspect = b.aspect };
    const mip = @min(r.mip, b.mip);
    const layer = @min(r.layer, b.layer);
    return .{
        .mip = mip,
        .mips = @max(r.mip + r.mips, b.mip + b.mips) - mip,
        .layer = layer,
        .layers = @max(r.layer + r.layers, b.layer + b.layers) - layer,
        .aspect = if (r.aspect == b.aspect) r.aspect else .all,
    };
}

/// The textures one scope (a pass, a dispatch) uses, each once with the union of its usages, and the views whose subresources were
/// already initialised for it.
const ScopeTextures = struct {
    items: [max_pass_textures]TextureUse = undefined,
    count: usize = 0,
    viewed: [max_bound_textures]*const texture_mod.TextureView = undefined,
    viewed_count: usize = 0,

    /// Notes that the scope uses `tex` as `usage`; returns its entry (null past the room for them).
    fn add(self: *ScopeTextures, tex: *Texture, usage: state.TextureUsage) ?*TextureUse {
        for (self.items[0..self.count]) |*i| if (i.tex == tex) {
            i.usages.insert(usage);
            return i;
        };
        if (self.count == self.items.len) return null; // the encoder refuses a scope with more
        self.items[self.count] = .{ .tex = tex, .usages = .initOne(usage) };
        self.count += 1;
        return &self.items[self.count - 1];
    }

    /// The state the scope has `tex` in.
    fn stateOf(self: *const ScopeTextures, dev: *const Device, tex: *const Texture) u32 {
        var found: *const TextureUse = &self.items[0];
        for (self.items[0..self.count]) |*i| if (i.tex == tex) {
            found = i;
        };
        std.debug.assert(found.tex == tex); // every texture asked about was added
        return scopeState(dev, found.tex, found.usages);
    }

    /// Whether `view` is seen for the first time (a view past the room for them is always new).
    fn newView(self: *ScopeTextures, view: *const texture_mod.TextureView) bool {
        for (self.viewed[0..self.viewed_count]) |v| if (v == view) return false;
        if (self.viewed_count < self.viewed.len) {
            self.viewed[self.viewed_count] = view;
            self.viewed_count += 1;
        }
        return true;
    }

    /// Notes what a texture binding does in `mode` and zero-fills the subresources of its view that nothing defined yet, which the
    /// shader may read (`ensureInit` records into `cmd`, ahead of the scope's barrier).
    fn bind(self: *ScopeTextures, dev: *Device, cmd: hal.Commands, t: bind_group_mod.TextureBinding, mode: bind_group_mod.ScopeMode) void {
        const tex = t.view.texture;
        var it = t.usages(mode).iterator();
        while (it.next()) |u| {
            const entry = self.add(tex, u) orelse continue;
            if (!u.writes()) entry.reads = spanOf(entry.reads, t.range());
        }
        if (self.newView(t.view)) ensureInit(dev, cmd, tex, t.range());
    }

    /// Adds the barrier of every texture to `batch`, which has room for one entry per texture and one more, and stamps the textures
    /// with `serial`. A texture the scope writes and reads (render to one mip, sample another) has its reads on the subresources
    /// its bound views cover.
    fn barriers(self: *ScopeTextures, dev: *const Device, batch: anytype, comptime capacity: usize, serial: u64) void {
        std.debug.assert(self.count < capacity);
        for (self.items[0..self.count]) |i| {
            _ = textureScopeOn(dev, batch, i.tex, i.usages, i.reads);
            i.tex.last_use_serial = serial;
        }
    }
};

/// The buffers and textures a pass's draws bind, each with the use it makes, noted once.
const PassUse = struct {
    dev: *Device,
    cmd: hal.Commands,
    textures: *ScopeTextures,
    buffers: hal.BufferScope,
    seen: [64]struct { buffer: *Buffer, usage: state.Usage } = undefined,
    count: usize = 0,
    serial: u64,

    /// Notes that the pass uses `buffer` as `usage`: the barrier that use needs joins the pass's one, and the buffer is stamped
    /// with the submission's serial. A pair noted before changes nothing (a repeated write would only wait for itself).
    fn note(self: *PassUse, buffer: *Buffer, usage: state.Usage) void {
        for (self.seen[0..self.count]) |s| if (s.buffer == buffer and s.usage == usage) return;
        if (self.count < self.seen.len) {
            self.seen[self.count] = .{ .buffer = buffer, .usage = usage };
            self.count += 1;
        }
        self.buffers.add(usage, buffer.tracker.use(usage), &buffer.hal.?);
        buffer.last_use_serial = self.serial;
    }

    /// Notes what one indirect draw reads besides what `draw` notes: its arguments, in the scratch when a pre-pass job rewrote them
    /// (`job`), else in the caller's buffer.
    fn indirectDraw(self: *PassUse, st: *const RenderState, indexed: bool, i: encoder.Indirect, job: ?indirect.Job) void {
        self.draw(st, indexed);
        if (job != null) return self.note(self.dev.prepass.buffer(), .indirect);
        self.note(i.buffer, .indirect);
        if (i.count) |cnt| self.note(cnt.buffer, .indirect);
    }

    /// Notes what one draw binds: the buffers and textures of its groups (as the stages of their layout entries use them), its
    /// vertex buffers and, for an indexed draw, the index buffer.
    fn draw(self: *PassUse, st: *const RenderState, indexed: bool) void {
        const p = st.pipeline orelse return;
        for (p.layout.?.groups, 0..) |_, i| {
            const group = st.groups[i] orelse continue;
            for (group.bound) |b| switch (b.res) {
                .buffer => |x| {
                    if (x.vertex) |u| self.note(x.buffer, u);
                    if (x.fragment) |u| self.note(x.buffer, u);
                },
                .texture => |x| self.textures.bind(self.dev, self.cmd, x, .render),
                .sampler => {},
            };
        }
        for (p.vertex, 0..) |layout, slot| {
            if (layout.attributes == 0) continue;
            if (st.vertex[slot]) |v| self.note(v.buffer, .vertex);
        }
        if (indexed) if (st.index) |ix| self.note(ix.buffer, .index);
    }
};

/// What the render pass being recorded has set, and what the backend has bound for it so far.
const RenderState = struct {
    pipeline: ?*render_pipeline_mod.RenderPipeline = null,
    groups: [layout_mod.max_groups]?*bind_group_mod.BindGroup = @splat(null),
    vertex: [render_pipeline_mod.max_vertex_buffers]?struct { buffer: *Buffer, offset: u64 } = @splat(null),
    index: ?struct { buffer: *Buffer, format: render_pipeline_mod.IndexFormat, offset: u64 } = null,
    bound_pipeline: ?*const render_pipeline_mod.RenderPipeline = null,
    bound_layout: ?*const layout_mod.PipelineLayout = null,
    bound_groups: [layout_mod.max_groups]?*const bind_group_mod.BindGroup = @splat(null),
    bound_vertex: [render_pipeline_mod.max_vertex_buffers]struct { buffer: ?*const Buffer, offset: u64 } = @splat(.{ .buffer = null, .offset = 0 }),
    bound_index: struct { buffer: ?*const Buffer, format: ?render_pipeline_mod.IndexFormat, offset: u64 } = .{ .buffer = null, .format = null, .offset = 0 },
    immediates: Immediates = .{},
};

/// A pass's immediates as `setImmediates` left them, and the layout they were last set for. The bytes are set before a draw or
/// dispatch whose layout has immediates, when they changed or the layout did, so a pipeline of another layout sees them too.
const Immediates = struct {
    bytes: [layout_mod.max_immediate_size]u8 = @splat(0),
    dirty: bool = false,
    set_for: ?*const layout_mod.PipelineLayout = null,

    fn write(self: *Immediates, offset: u32, bytes: []const u8) void {
        @memcpy(self.bytes[offset..][0..bytes.len], bytes);
        self.dirty = true;
    }

    /// Sets the bytes of `l`'s immediates on `cmd` when they are not what the bound pipeline of `l` sees, after it is bound.
    fn flush(self: *Immediates, dev: *Device, cmd: hal.Commands, compute: bool, l: *const layout_mod.PipelineLayout) void {
        if (l.immediate_size == 0 or (!self.dirty and self.set_for == l)) return;
        dev.hal.setImmediates(cmd, compute, &l.hal.?, self.bytes[0..l.immediate_size]);
        self.dirty = false;
        self.set_for = l;
    }
};

/// Gathers what the draws in `rest` (the commands after a pass's begin, up to its end) bind, by following the state they set: the
/// buffers are joined in the returned scope and the textures are noted in `textures`.
fn gatherPassUse(dev: *Device, cmd: hal.Commands, rest: []const encoder.Command, serial: u64, textures: *ScopeTextures) hal.BufferScope {
    var gathered: PassUse = .{ .dev = dev, .cmd = cmd, .textures = textures, .buffers = .init(&dev.hal, cmd), .serial = serial };
    var st: RenderState = .{};
    var walk: indirect.Walk = .{ .dev = dev };
    for (rest) |*command| {
        const job = walk.step(command);
        switch (command.*) {
            .end_render_pass => break,
            .set_render_pipeline => |p| st.pipeline = p,
            .set_bind_group => |g| st.groups[g.index] = g.group,
            .set_vertex_buffer => |v| st.vertex[v.slot] = .{ .buffer = v.buffer, .offset = v.offset },
            .set_index_buffer => |v| st.index = .{ .buffer = v.buffer, .format = v.format, .offset = v.offset },
            .draw => gathered.draw(&st, false),
            .draw_indexed => gathered.draw(&st, true),
            .draw_indirect => |i| gathered.indirectDraw(&st, false, i, job),
            .draw_indexed_indirect => |i| gathered.indirectDraw(&st, true, i, job),
            else => {},
        }
    }
    return gathered.buffers;
}

fn loadOf(clear: bool) hal.PassDesc.Load {
    return if (clear) .clear else .load;
}

/// The depth-stencil attachment of a pass: each aspect the format has. A read-only aspect is loaded and not stored; `native` is
/// the state the pass has the texture in. An aspect that is writable and holds nothing defined is cleared to zero in place of a
/// load.
fn depthOf(d: encoder.DepthAttachment, native: u32) hal.PassDesc.Depth {
    const tex = d.view.texture;
    const unwritten_depth = d.has_depth and !d.depth_read_only and !d.depth_clear and tex.isUninitLocked(attachmentRange(d.view, .depth));
    const unwritten_stencil = d.has_stencil and !d.stencil_read_only and !d.stencil_clear and tex.isUninitLocked(attachmentRange(d.view, .stencil));
    return .{
        .view = &d.view.hal.?,
        .state = native,
        .resolved = tex.resolved.?,
        .has_depth = d.has_depth,
        .has_stencil = d.has_stencil,
        .depth_load = if (d.depth_read_only) .load else loadOf(d.depth_clear or unwritten_depth),
        .depth_store = if (d.depth_read_only) .none else if (d.depth_discard) .discard else .store,
        .depth_clear = if (unwritten_depth) 0 else d.depth_clear_value,
        .stencil_load = if (d.stencil_read_only) .load else loadOf(d.stencil_clear or unwritten_stencil),
        .stencil_store = if (d.stencil_read_only) .none else if (d.stencil_discard) .discard else .store,
        .stencil_clear = if (unwritten_stencil) 0 else d.stencil_clear_value,
    };
}

/// A render pass's description with the attachments it points at, kept from the pass's begin to its end (`hal.Device.endPass`
/// is given it again).
const OpenPass = struct {
    colors: [8]hal.PassDesc.Color = undefined,
    desc: hal.PassDesc = undefined,
};

/// Test builds: called with each pass description `hal.Device.beginPass` (`begin`) and `hal.Device.endPass` are given.
pub var pass_observer: if (builtin.is_test) ?*const fn (*const hal.PassDesc, bool) void else void = if (builtin.is_test) null else {};

fn observePass(desc: *const hal.PassDesc, begin: bool) void {
    if (builtin.is_test) if (pass_observer) |f| f(desc, begin);
}

/// Records one render pass's start: the barriers of its attachments (one scope each texture) and of the buffers its draws bind (one
/// scope for the whole pass, `rest` being what the pass records), then the pass itself, described in `open`, then the state WebGPU
/// starts a pass with: the viewport and scissor of the whole attachments and a stencil reference of 0.
fn beginPass(dev: *Device, cmd: hal.Commands, pass: *const encoder.RenderPass, rest: []const encoder.Command, serial: u64, open: *OpenPass) void {
    // A read-only aspect is only loaded, and a read-only state cannot be cleared into: whatever it holds that nobody defined is
    // zero-filled before the pass.
    if (pass.depth) |d| {
        if (d.has_depth and d.depth_read_only) ensureInit(dev, cmd, d.view.texture, attachmentRange(d.view, .depth));
        if (d.has_stencil and d.stencil_read_only) ensureInit(dev, cmd, d.view.texture, attachmentRange(d.view, .stencil));
    }
    // The pass's indirect draws whose arguments need rewriting are rewritten first, outside the pass.
    var jobs: indirect.PassJobs = .init(dev, rest);
    if (jobs.next() != null) dev.prepass.run(dev, cmd, indirect.PassJobs.init(dev, rest), serial);
    var textures: ScopeTextures = .{};
    for (pass.colors) |att| {
        _ = textures.add(att.view.texture, .color_attachment);
        if (att.resolve) |target| _ = textures.add(target.texture, .color_attachment);
    }
    if (pass.depth) |d| _ = textures.add(d.view.texture, if (d.readOnly()) .depth_stencil_read else .depth_stencil_write);
    const buffers = gatherPassUse(dev, cmd, rest, serial, &textures);
    var batch: hal.Barriers(max_pass_textures + 1) = .init(&dev.hal);
    batch.addScope(&buffers);
    textures.barriers(dev, &batch, max_pass_textures + 1, serial);
    dev.hal.emitBarriers(cmd, &batch);
    for (pass.colors, open.colors[0..pass.colors.len]) |att, *color| {
        const tex = att.view.texture;
        // Loading a subresource nobody has written (or that a pass discarded) reads zeros: a load becomes a clear to zero.
        const unwritten = !att.clear and tex.isUninitLocked(attachmentRange(att.view, .all));
        color.* = .{
            .view = &att.view.hal.?,
            .state = textures.stateOf(dev, tex),
            .load = loadOf(att.clear or unwritten),
            .store = if (att.discard) .discard else .store,
            .clear = if (unwritten) .{ 0, 0, 0, 0 } else att.clear_value,
            .resolved = tex.resolved.?,
        };
        if (att.resolve) |target| color.resolve = .{ .view = &target.hal.?, .state = textures.stateOf(dev, target.texture), .resolved = target.texture.resolved.? };
    }
    open.desc = .{
        .width = pass.width,
        .height = pass.height,
        .samples = pass.samples,
        .colors = open.colors[0..pass.colors.len],
        .depth = if (pass.depth) |d| depthOf(d, textures.stateOf(dev, d.view.texture)) else null,
    };
    // What the pass leaves behind: defined contents if stored, undefined (so uninitialised again) if discarded. A resolve target is
    // written whole, whatever happens to the multisampled attachment.
    for (pass.colors) |att| {
        att.view.texture.setInitLocked(attachmentRange(att.view, .all), !att.discard);
        if (att.resolve) |target| target.texture.setInitLocked(attachmentRange(target, .all), true);
    }
    if (pass.depth) |d| {
        if (d.has_depth and !d.depth_read_only) d.view.texture.setInitLocked(attachmentRange(d.view, .depth), !d.depth_discard);
        if (d.has_stencil and !d.stencil_read_only) d.view.texture.setInitLocked(attachmentRange(d.view, .stencil), !d.stencil_discard);
    }
    beginTimestamps(dev, cmd, pass.timestamps, rest, serial);
    observePass(&open.desc, true);
    dev.hal.beginPass(cmd, &open.desc);
    dev.hal.setViewport(cmd, 0, 0, @floatFromInt(pass.width), @floatFromInt(pass.height), 0, 1);
    dev.hal.setScissor(cmd, 0, 0, pass.width, pass.height);
    dev.hal.setStencilReference(cmd, 0);
}

/// Writes the timestamp of query `index` of `set` at the point the pass's commands reach: once everything recorded before it is
/// done, which is where WebGPU puts the start of a pass and, written after the pass, its end.
fn writeTimestamp(dev: *Device, cmd: hal.Commands, set: *query_mod.QuerySet, index: u32) void {
    dev.hal.writeTimestamp(cmd, &set.hal.?, index);
}

/// The query resets of one pass, merged into runs of adjacent queries of one set as they are added.
const PassResets = struct {
    dev: *Device,
    cmd: hal.Commands,
    serial: u64,
    run: ?struct { set: *query_mod.QuerySet, first: u32, count: u32 } = null,

    /// Resets query `index` of `set`, with the run before it when it extends it. The set is stamped with the submission's serial.
    fn add(self: *PassResets, set: *query_mod.QuerySet, index: u32) void {
        set.last_use_serial = self.serial;
        if (self.run) |*r| if (r.set == set and r.first + r.count == index) {
            r.count += 1;
            return;
        };
        self.flush();
        self.run = .{ .set = set, .first = index, .count = 1 };
    }

    /// Records the run being gathered.
    fn flush(self: *PassResets) void {
        const r = self.run orelse return;
        self.dev.hal.resetQueries(self.cmd, &r.set.hal.?, r.first, r.count);
        self.run = null;
    }
};

/// Resets every query a pass writes, `ts` at its ends and the timestamps written inside it (`rest` being what the pass records),
/// and writes its beginning timestamp. A query is reset before every write and no reset may be inside a render pass, so the resets
/// all come before the pass; the encoder made sure the pass writes each query once.
fn beginTimestamps(dev: *Device, cmd: hal.Commands, ts: ?encoder.TimestampWrites, rest: []const encoder.Command, serial: u64) void {
    var resets: PassResets = .{ .dev = dev, .cmd = cmd, .serial = serial };
    if (ts) |w| {
        if (w.begin) |b| resets.add(w.set, b);
        if (w.end) |e| resets.add(w.set, e);
    }
    for (rest) |command| switch (command) {
        .end_render_pass, .end_compute_pass => break,
        .write_timestamp, .begin_occlusion_query => |q| resets.add(q.set, q.index),
        else => {},
    };
    resets.flush();
    if (ts) |w| if (w.begin) |b| writeTimestamp(dev, cmd, w.set, b);
}

/// Records a `resolveQuerySet`: the queries the command buffer wrote are copied as 64-bit values, each run in one call, with the
/// copy waiting for them; the ones it did not write are zero-filled, since a copy that waits for a query nobody writes never ends.
fn resolveQueries(dev: *Device, cmd: hal.Commands, r: encoder.QueryResolve, serial: u64) void {
    var batch: hal.Barriers(1) = .init(&dev.hal);
    batch.addBuffer(.copy_dst, r.dst.tracker.use(.copy_dst), &r.dst.hal.?);
    dev.hal.emitBarriers(cmd, &batch);
    const bytes = query_mod.result_bytes;
    var at: usize = 0;
    while (at < r.written.len) {
        var end = at + 1;
        while (end < r.written.len and r.written[end] == r.written[at]) end += 1;
        const offset = r.dst_offset + at * bytes;
        const run: u32 = @intCast(end - at);
        if (r.written[at]) {
            dev.hal.copyQueryResults(cmd, &r.set.hal.?, r.first + @as(u32, @intCast(at)), run, &r.dst.hal.?, offset);
        } else {
            dev.hal.clearBuffer(cmd, &r.dst.hal.?, offset, run * bytes);
        }
        at = end;
    }
    r.set.last_use_serial = serial;
    r.dst.last_use_serial = serial;
}

/// The one subresource an attachment view is, in `aspect` (a texture of a single aspect ignores it).
fn attachmentRange(view: *const texture_mod.TextureView, aspect: @import("format.zig").Aspect) Texture.SubRange {
    return .{ .mip = view.info.base_mip, .layer = view.info.base_layer, .layers = 1, .aspect = aspect };
}

/// Ends the render pass `open` describes. A discarded attachment was stored as nothing defined and is already marked uninitialised;
/// the next use that reads it zero-fills it (see `ensureInit`), or the next pass that loads it clears it.
fn endPass(dev: *Device, cmd: hal.Commands, open: *const OpenPass) void {
    observePass(&open.desc, false);
    dev.hal.endPass(cmd, &open.desc);
}

/// What the compute pass being recorded has set, and what the backend has bound for it so far.
const ComputeState = struct {
    pipeline: ?*pipeline_mod.ComputePipeline = null,
    groups: [layout_mod.max_groups]?*bind_group_mod.BindGroup = @splat(null),
    bound_pipeline: ?*const pipeline_mod.ComputePipeline = null,
    bound_layout: ?*const layout_mod.PipelineLayout = null,
    bound_groups: [layout_mod.max_groups]?*const bind_group_mod.BindGroup = @splat(null),
    immediates: Immediates = .{},
};

/// How a dispatch gets its workgroup counts: given, or from the arguments a pre-pass job rewrote into the scratch.
const Dispatch = union(enum) {
    direct: [3]u32,
    indirect: indirect.Job,
};

/// Records one indirect dispatch: its pre-pass job (which binds its own pipeline and group, so the pass's are bound again after),
/// then the dispatch, reading what the job wrote.
fn dispatchIndirect(dev: *Device, cmd: hal.Commands, st: *ComputeState, job: indirect.Job, serial: u64) void {
    dev.prepass.run(dev, cmd, indirect.OneJob{ .job = job }, serial);
    st.bound_pipeline = null;
    st.bound_layout = null;
    st.immediates.set_for = null;
    dispatchCompute(dev, cmd, st, .{ .indirect = job }, serial);
}

/// Records one dispatch: the barriers of every buffer the groups bind (one scope) and of every texture (zero-filled first if
/// nothing defined it), the pipeline and the groups that changed since the last dispatch, then the dispatch itself.
fn dispatchCompute(dev: *Device, cmd: hal.Commands, st: *ComputeState, how: Dispatch, serial: u64) void {
    const p = st.pipeline.?;
    const l = p.layout.?;
    var buffers: hal.BufferScope = .init(&dev.hal, cmd);
    if (how == .indirect) {
        const scratch = dev.prepass.buffer();
        buffers.add(.indirect, scratch.tracker.use(.indirect), &scratch.hal.?);
    }
    var textures: ScopeTextures = .{};
    for (l.groups, 0..) |_, i| for (st.groups[i].?.bound) |b| switch (b.res) {
        .buffer => |x| {
            const usage = x.compute orelse continue;
            buffers.add(usage, x.buffer.tracker.use(usage), &x.buffer.hal.?);
            x.buffer.last_use_serial = serial;
        },
        .texture => |x| textures.bind(dev, cmd, x, .compute),
        .sampler => {},
    };
    var batch: hal.Barriers(max_bound_textures + 1) = .init(&dev.hal);
    batch.addScope(&buffers);
    textures.barriers(dev, &batch, max_bound_textures + 1, serial);
    dev.hal.emitBarriers(cmd, &batch);
    if (st.bound_pipeline != p) {
        dev.hal.bindComputePipeline(cmd, &p.hal.?);
        st.bound_pipeline = p;
    }
    bindGroups(dev, cmd, true, l, &st.groups, &st.bound_layout, &st.bound_groups);
    st.immediates.flush(dev, cmd, true, l);
    switch (how) {
        .direct => |count| dev.hal.dispatch(cmd, count[0], count[1], count[2]),
        .indirect => |job| dev.hal.dispatchIndirect(cmd, &dev.prepass.buffer().hal.?, job.outOffset(), job.params.constants != 0),
    }
}

/// Binds the groups of `groups` that differ from what `bound_groups` says is bound for `layout`; a different layout than last time
/// forgets them all.
fn bindGroups(dev: *Device, cmd: hal.Commands, compute: bool, layout: *const layout_mod.PipelineLayout, groups: *const [layout_mod.max_groups]?*bind_group_mod.BindGroup, bound_layout: *?*const layout_mod.PipelineLayout, bound_groups: *[layout_mod.max_groups]?*const bind_group_mod.BindGroup) void {
    if (bound_layout.* != layout) {
        bound_layout.* = layout;
        bound_groups.* = @splat(null);
    }
    for (layout.groups, 0..) |_, i| {
        const group = groups[i].?;
        if (bound_groups[i] == group) continue;
        dev.hal.bindGroup(cmd, compute, &layout.hal.?, @intCast(i), &group.hal.?);
        bound_groups[i] = group;
    }
}

/// Records one indirect draw as `draw` binds for one, reading the arguments a pre-pass job rewrote into the scratch (`job`), or
/// else the caller's.
fn drawIndirect(dev: *Device, cmd: hal.Commands, st: *RenderState, comptime indexed: bool, i: encoder.Indirect, job: ?indirect.Job) void {
    bindDraw(dev, cmd, st, indexed);
    if (job) |j| {
        const scratch = &dev.prepass.buffer().hal.?;
        dev.hal.drawIndirect(cmd, .{
            .buffer = scratch,
            .offset = j.outOffset(),
            .indexed = indexed,
            .constants = j.params.constants != 0,
            .max = i.max,
            .count = if (i.count != null) .{ .buffer = scratch, .offset = j.countOffset() } else null,
        });
    } else dev.hal.drawIndirect(cmd, .{
        .buffer = &i.buffer.hal.?,
        .offset = i.offset,
        .indexed = indexed,
        .constants = false,
        .max = i.max,
        .count = if (i.count) |cnt| .{ .buffer = &cnt.buffer.hal.?, .offset = cnt.offset } else null,
    });
}

/// Records one draw: the pipeline, groups, vertex buffers and index buffer that changed since the last draw, then the draw.
fn draw(dev: *Device, cmd: hal.Commands, st: *RenderState, comptime indexed: bool, args: anytype) void {
    bindDraw(dev, cmd, st, indexed);
    if (indexed) {
        dev.hal.drawIndexed(cmd, args.index_count, args.instance_count, args.first_index, args.base_vertex, args.first_instance);
    } else {
        dev.hal.draw(cmd, args.vertex_count, args.instance_count, args.first_vertex, args.first_instance);
    }
}

/// Binds what changed since the last draw: the pipeline, groups, immediates, vertex buffers and (`indexed`) the index buffer.
fn bindDraw(dev: *Device, cmd: hal.Commands, st: *RenderState, indexed: bool) void {
    const p = st.pipeline.?;
    if (st.bound_pipeline != p) {
        dev.hal.bindRenderPipeline(cmd, &p.hal.?);
        st.bound_pipeline = p;
    }
    bindGroups(dev, cmd, false, p.layout.?, &st.groups, &st.bound_layout, &st.bound_groups);
    st.immediates.flush(dev, cmd, false, p.layout.?);
    for (p.vertex, 0..) |layout, slot| {
        if (layout.attributes == 0) continue;
        const v = st.vertex[slot].?;
        if (st.bound_vertex[slot].buffer == v.buffer and st.bound_vertex[slot].offset == v.offset) continue;
        dev.hal.bindVertexBuffer(cmd, @intCast(slot), &v.buffer.hal.?, v.offset);
        st.bound_vertex[slot] = .{ .buffer = v.buffer, .offset = v.offset };
    }
    if (indexed) {
        const ix = st.index.?;
        if (st.bound_index.buffer != ix.buffer or st.bound_index.offset != ix.offset or st.bound_index.format != ix.format) {
            dev.hal.bindIndexBuffer(cmd, &ix.buffer.hal.?, ix.offset, ix.format);
            st.bound_index = .{ .buffer = ix.buffer, .format = ix.format, .offset = ix.offset };
        }
    }
}

/// Records every command of `cbs` into `cmd`, tracking the state of the buffers and textures they use and stamping them with
/// `serial`. Returns whether a buffer the CPU may map to read was written (the caller then ends the buffer with a `hostBarrier`).
pub fn record(dev: *Device, cmd: hal.Commands, cbs: []const *encoder.CommandBuffer, serial: u64) bool {
    var host_visible_write = false;
    for (cbs) |cb| {
        var compute: ComputeState = .{};
        var render: RenderState = .{};
        var in_render = false;
        var pass_timestamps: ?encoder.TimestampWrites = null;
        var open: OpenPass = .{};
        var walk: indirect.Walk = .{ .dev = dev };
        for (cb.commands, 0..) |*command, at| {
            const job = walk.step(command);
            switch (command.*) {
                .copy_buffer => |copy| {
                    var batch: hal.Barriers(2) = .init(&dev.hal);
                    batch.addBuffer(.copy_src, copy.src.tracker.use(.copy_src), &copy.src.hal.?);
                    batch.addBuffer(.copy_dst, copy.dst.tracker.use(.copy_dst), &copy.dst.hal.?);
                    dev.hal.emitBarriers(cmd, &batch);
                    dev.hal.copyBuffer(cmd, &copy.src.hal.?, copy.src_offset, &copy.dst.hal.?, copy.dst_offset, copy.size);
                    copy.src.last_use_serial = serial;
                    copy.dst.last_use_serial = serial;
                    if (copy.dst.usage & map_read != 0) host_visible_write = true;
                },
                .copy_buffer_to_texture => |copy| {
                    prepareWrite(dev, cmd, copy.texture, copy.region, copy.extent);
                    var batch: hal.Barriers(2) = .init(&dev.hal);
                    batch.addBuffer(.copy_src, copy.buffer.tracker.use(.copy_src), &copy.buffer.hal.?);
                    const native = textureScope(dev, &batch, copy.texture, copy_dst_only);
                    dev.hal.emitBarriers(cmd, &batch);
                    dev.hal.copyBufferToTexture(cmd, &copy.buffer.hal.?, copy.texture, native, .{ .region = copy.region, .extent = copy.extent, .offset = copy.offset, .row_texels = copy.row_texels, .image_rows = copy.image_rows });
                    copy.buffer.last_use_serial = serial;
                    copy.texture.last_use_serial = serial;
                },
                .copy_texture_to_buffer => |copy| {
                    ensureInit(dev, cmd, copy.texture, texture_mod.copyRange(copy.texture.info, copy.region, copy.extent));
                    var batch: hal.Barriers(2) = .init(&dev.hal);
                    batch.addBuffer(.copy_dst, copy.buffer.tracker.use(.copy_dst), &copy.buffer.hal.?);
                    const native = textureScope(dev, &batch, copy.texture, copy_src_only);
                    dev.hal.emitBarriers(cmd, &batch);
                    dev.hal.copyTextureToBuffer(cmd, copy.texture, native, &copy.buffer.hal.?, .{ .region = copy.region, .extent = copy.extent, .offset = copy.offset, .row_texels = copy.row_texels, .image_rows = copy.image_rows });
                    copy.buffer.last_use_serial = serial;
                    copy.texture.last_use_serial = serial;
                    if (copy.buffer.usage & map_read != 0) host_visible_write = true;
                },
                .copy_texture_to_texture => |copy| {
                    ensureInit(dev, cmd, copy.src, texture_mod.copyRange(copy.src.info, copy.src_region, copy.extent));
                    prepareWrite(dev, cmd, copy.dst, copy.dst_region, copy.extent);
                    var batch: hal.Barriers(2) = .init(&dev.hal);
                    var src_state: u32 = undefined;
                    var dst_state: u32 = undefined;
                    if (copy.src == copy.dst) {
                        // One texture on both sides: one scope that wants two states, so it is one that does both, its read on the
                        // source's subresources.
                        const from = texture_mod.copyRange(copy.src.info, copy.src_region, copy.extent);
                        src_state = textureScopeOn(dev, &batch, copy.src, state.TextureUsages.initMany(&.{ .copy_src, .copy_dst }), .{ .mip = from.mip, .layer = from.layer, .layers = from.layers });
                        dst_state = src_state;
                    } else {
                        src_state = textureScope(dev, &batch, copy.src, copy_src_only);
                        dst_state = textureScope(dev, &batch, copy.dst, copy_dst_only);
                    }
                    dev.hal.emitBarriers(cmd, &batch);
                    dev.hal.copyTexture(cmd, copy.src, src_state, copy.src_region, copy.dst, dst_state, copy.dst_region, copy.extent);
                    copy.src.last_use_serial = serial;
                    copy.dst.last_use_serial = serial;
                },
                .begin_render_pass => |*pass| {
                    render = .{};
                    in_render = true;
                    pass_timestamps = pass.timestamps;
                    beginPass(dev, cmd, pass, cb.commands[at + 1 ..], serial, &open);
                },
                .end_render_pass => {
                    in_render = false;
                    endPass(dev, cmd, &open);
                    if (pass_timestamps) |ts| if (ts.end) |e| writeTimestamp(dev, cmd, ts.set, e);
                    pass_timestamps = null;
                },
                .resolve_query_set => |r| resolveQueries(dev, cmd, r, serial),
                .begin_compute_pass => |ts| {
                    compute = .{};
                    pass_timestamps = ts;
                    beginTimestamps(dev, cmd, ts, cb.commands[at + 1 ..], serial);
                },
                .end_compute_pass => {
                    if (pass_timestamps) |ts| if (ts.end) |e| writeTimestamp(dev, cmd, ts.set, e);
                    pass_timestamps = null;
                },
                .write_timestamp => |q| writeTimestamp(dev, cmd, q.set, q.index),
                .begin_occlusion_query => |q| dev.hal.beginOcclusionQuery(cmd, &q.set.hal.?, q.index),
                .end_occlusion_query => |q| dev.hal.endOcclusionQuery(cmd, &q.set.hal.?, q.index),
                .set_compute_pipeline => |p| compute.pipeline = p,
                .set_bind_group => |g| if (in_render) {
                    render.groups[g.index] = g.group;
                } else {
                    compute.groups[g.index] = g.group;
                },
                .set_immediates => |*s| if (in_render) render.immediates.write(s.offset, s.bytes()) else compute.immediates.write(s.offset, s.bytes()),
                .dispatch => |d| dispatchCompute(dev, cmd, &compute, .{ .direct = .{ d.x, d.y, d.z } }, serial),
                .dispatch_indirect => dispatchIndirect(dev, cmd, &compute, job.?, serial),
                .set_render_pipeline => |p| render.pipeline = p,
                .set_vertex_buffer => |v| render.vertex[v.slot] = .{ .buffer = v.buffer, .offset = v.offset },
                .set_index_buffer => |v| render.index = .{ .buffer = v.buffer, .format = v.format, .offset = v.offset },
                .set_viewport => |v| dev.hal.setViewport(cmd, v.x, v.y, v.width, v.height, v.min_depth, v.max_depth),
                .set_scissor => |r| dev.hal.setScissor(cmd, r.x, r.y, r.width, r.height),
                .set_stencil_reference => |ref| dev.hal.setStencilReference(cmd, ref),
                .draw => |d| draw(dev, cmd, &render, false, d),
                .draw_indexed => |d| draw(dev, cmd, &render, true, d),
                .draw_indirect => |i| drawIndirect(dev, cmd, &render, false, i, job),
                .draw_indexed_indirect => |i| drawIndirect(dev, cmd, &render, true, i, job),
                .push_debug_group => |name| dev.hal.beginLabel(cmd, name),
                .pop_debug_group => dev.hal.endLabel(cmd),
            }
        }
    }
    return host_visible_write;
}
