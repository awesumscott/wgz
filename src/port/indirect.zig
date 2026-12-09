//! Indirect draws and dispatches (docs/design/native-features.md, N6). The encoder checks what it can see (the buffer, its usage
//! and bounds); what WebGPU says of the arguments themselves is the GPU's to check, since only the GPU reads them. A compute
//! pre-pass does it: the records are copied into a scratch buffer of the device's, the port's own shader (`internal_shaders.zig`)
//! rewrites each into a record the driver may run as it stands (a call WebGPU makes do nothing does nothing), led by the system
//! constants a backend wants beside the arguments, and the draw or dispatch reads the rewritten record.
//!
//! A batch is the jobs of one render pass, run before the pass begins, or the one job of a dispatch, run just before it; each batch
//! starts at the scratch's beginning (the tracker orders it after the last one's reads). `Walk` lays the jobs out, and is run the
//! same way by `prepare` (the scratch's size), by the pass's start (the jobs) and by the draws (where their records are).
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const port_shaders = @import("port_shaders");
const hal = @import("hal.zig");
const state = @import("state.zig");
const encoder = @import("encoder.zig");
const layout_mod = @import("layout.zig");
const bind_group_mod = @import("bind_group.zig");
const buffer_mod = @import("buffer.zig");
const render_pipeline_mod = @import("render_pipeline.zig");
const pipeline_mod = @import("pipeline.zig");
const Device = @import("device.zig").Device;
const Buffer = buffer_mod.Buffer;

/// What the pre-pass shader reads from immediates for one job: `internal_shaders.indirect_prepass`'s `Job`.
pub const Params = extern struct {
    /// The word of `data` the first record read is at, and the one the first record written goes to.
    src: u32,
    dst: u32,
    /// Records.
    count: u32 = 1,
    /// Words from one record read to the next.
    stride: u32,
    /// 0 a draw, 1 an indexed draw, 2 a dispatch.
    kind: u32,
    /// 1 when the device has `indirect_first_instance`.
    first_instance: u32,
    /// An indexed draw's indices bound; a dispatch's most workgroups on an axis.
    limit: u32,
    /// Words of system constants before each record written.
    constants: u32,
    /// The word holding the count of a multi-draw that reads one, or `no_count`; and the word its clamped value goes to.
    count_src: u32 = no_count,
    count_dst: u32 = 0,
};

/// `Params.count_src` of a job without a count to read.
pub const no_count: u32 = 0xffff_ffff;

/// Invocations per workgroup of the pre-pass shader.
const workgroup_size = 64;

/// One job of a batch: copy `bytes` of `source` from `source_offset` to the word `params.src` of the scratch (and a multi-draw's
/// count word from `count_source` to `params.count_src`), then rewrite them.
pub const Job = struct {
    source: *Buffer,
    source_offset: u64,
    bytes: u32,
    count_source: ?encoder.IndirectCount = null,
    params: Params,

    /// The scratch's words the job uses, read and written: the records and the count word each way.
    pub fn words(self: Job) u32 {
        const count: u32 = @intFromBool(self.count_source != null);
        return self.bytes / 4 + self.outWords() + 2 * count;
    }

    /// The words of the records the job writes.
    fn outWords(self: Job) u32 {
        return self.params.count * (self.params.constants + kindWords(self.params.kind));
    }

    /// The byte offset in the scratch of the first record written, for the draw or dispatch.
    pub fn outOffset(self: Job) u64 {
        return @as(u64, self.params.dst) * 4;
    }

    /// The byte offset in the scratch of the count written, for a multi-draw that reads one.
    pub fn countOffset(self: Job) u64 {
        return @as(u64, self.params.count_dst) * 4;
    }
};

fn kindWords(kind: u32) u32 {
    return switch (kind) {
        0 => 4,
        1 => 5,
        else => 3,
    };
}

/// Follows a command stream as `translate.record` does and lays out the job of each indirect call that needs one. Every walk over
/// the same commands from the same start gives the same jobs at the same words.
pub const Walk = struct {
    dev: *Device,
    render: ?*render_pipeline_mod.RenderPipeline = null,
    compute: ?*pipeline_mod.ComputePipeline = null,
    /// Indices in the bound index buffer's range.
    indices: u32 = 0,
    /// The scratch words the jobs of the current batch take so far, held at the most a u32 counts (`std.math.maxInt(u32)`, which no
    /// device's storage binding holds, so a batch that reaches it is refused as out of memory, and its jobs never run).
    used: u32 = 0,

    /// Follows `command`; returns the job of an indirect call that needs one. A render pass starts a batch; so does each dispatch.
    pub fn step(self: *Walk, command: *const encoder.Command) ?Job {
        switch (command.*) {
            .begin_render_pass => {
                self.used = 0;
                self.render = null;
                self.indices = 0;
            },
            .set_render_pipeline => |p| self.render = p,
            .set_compute_pipeline => |p| self.compute = p,
            .set_index_buffer => |ix| self.indices = @intCast(@min(ix.size / ix.format.size(), std.math.maxInt(u32))),
            .draw_indirect => |i| return self.job(.draw, i, hal.drawConstantWords(&self.render.?.hal.?)),
            .draw_indexed_indirect => |i| return self.job(.draw_indexed, i, hal.drawConstantWords(&self.render.?.hal.?)),
            .dispatch_indirect => |i| {
                self.used = 0;
                return self.job(.dispatch, i, hal.dispatchConstantWords(&self.compute.?.hal.?));
            },
            else => {},
        }
        return null;
    }

    fn job(self: *Walk, kind: encoder.IndirectKind, i: encoder.Indirect, constants: u32) ?Job {
        const first_instance = self.dev.features.contains(.indirect_first_instance);
        // A plain draw is the driver's to run as it stands when nothing needs checking and the backend wants no constants.
        if (kind == .draw and first_instance and constants == 0) return null;
        const rec = kind.size() / 4;
        const counted: u32 = @intFromBool(i.count != null);
        const read = rec * i.max + counted;
        const base: u64 = self.used;
        const j: Job = .{
            .source = i.buffer,
            .source_offset = i.offset,
            .bytes = kind.size() * i.max,
            .count_source = i.count,
            .params = .{
                .src = self.used,
                .dst = held(base + read),
                .count = i.max,
                .stride = rec,
                .count_src = if (i.count != null) held(base + rec * i.max) else no_count,
                .count_dst = if (i.count != null) held(base + read + i.max * (rec + constants)) else 0,
                .kind = @backingInt(kind),
                .first_instance = @intFromBool(first_instance),
                .limit = switch (kind) {
                    .draw => 0,
                    .draw_indexed => self.indices,
                    .dispatch => self.dev.limits.maxComputeWorkgroupsPerDimension,
                },
                .constants = constants,
            },
        };
        self.used = held(base + j.words());
        return j;
    }

    /// `words` as a word count of a batch: at most what a u32 holds.
    fn held(words: u64) u32 {
        return @intCast(@min(words, std.math.maxInt(u32)));
    }
};

/// The most scratch words one batch of `commands` needs (0 when no call needs a job).
pub fn scratchWords(dev: *Device, commands: []const encoder.Command) u32 {
    var walk: Walk = .{ .dev = dev };
    var most: u32 = 0;
    for (commands) |*command| {
        if (walk.step(command) != null) most = @max(most, walk.used);
    }
    return most;
}

/// The device's pre-pass: its pipeline, made at the first job, and the scratch, grown to the largest batch submitted. Both are
/// the device's alone (no reference counts: they would keep the device alive), and go with it (`deinit`).
pub const Prepass = struct {
    pipeline: ?Pipeline = null,
    scratch: ?Scratch = null,

    const Pipeline = struct {
        module: hal.ShaderModule,
        /// One read-write storage buffer, visible to compute: the core's layout struct, which the backend's calls take, held here.
        group_layout: layout_mod.BindGroupLayout,
        layout: hal.PipelineLayout,
        pipeline: hal.ComputePipeline,
    };

    /// The scratch buffer, a core buffer struct (its tracker orders the batches) the device holds, and the group binding it whole.
    const Scratch = struct {
        buffer: Buffer,
        group: hal.BindGroup,
    };

    const entries = [_]layout_mod.Entry{.{ .binding = 0, .visibility = c.WGPUShaderStage_Compute, .kind = .{ .buffer = .{ .kind = .storage, .min_size = 0 } } }};

    /// The smallest scratch, in bytes.
    const min_bytes: u64 = 4096;

    /// Makes the pipeline and a scratch of at least `words`, unless there are. A smaller scratch is freed once submission `serial`,
    /// the last that may use it, is done. Caller holds the device mutex.
    pub fn prepare(self: *Prepass, dev: *Device, words: u32, serial: u64) (hal.Error || error{OutOfMemory})!void {
        if (words == 0) return;
        const bytes = @as(u64, words) * 4;
        // The pre-pass binds the scratch whole. A batch beyond the device's storage binding (more than some million records in
        // one render pass) is refused as out of memory.
        if (bytes > dev.limits.maxStorageBufferBindingSize) return error.OutOfDeviceMemory;
        if (self.pipeline == null) self.pipeline = try makePipeline(dev);
        if (self.scratch) |s| if (s.buffer.size >= bytes) return;
        var size = min_bytes;
        while (size < bytes) size *= 2;
        size = @min(size, dev.limits.maxStorageBufferBindingSize);
        const usage: u64 = c.WGPUBufferUsage_Storage | c.WGPUBufferUsage_Indirect | c.WGPUBufferUsage_CopyDst;
        const made = try dev.createBufferLocked(size, usage, .device_local);
        errdefer dev.freeBufferLocked(made, 0);
        const p = &self.pipeline.?;
        var next: Scratch = .{ .buffer = .{ .object = .init(.buffer), .device = dev, .id = 0, .size = size, .usage = usage, .hal = made }, .group = undefined };
        const bound = [_]bind_group_mod.Bound{.{ .binding = 0, .res = .{ .buffer = .{ .buffer = &next.buffer, .offset = 0, .size = size, .vertex = null, .fragment = null, .compute = .storage_write_compute } } }};
        const scratch = try dev.hal.bindGroupScratch(&p.group_layout.hal.?, 1);
        defer dev.hal.freeBindGroupScratch(scratch);
        try dev.reserveBindGroupLocked();
        next.group = dev.hal.createBindGroup(&scratch, &p.group_layout, &bound) catch |e| {
            dev.resources -= 1;
            return e;
        };
        if (self.scratch) |old| self.free(dev, old, serial);
        self.scratch = next;
    }

    fn makePipeline(dev: *Device) (hal.Error || error{OutOfMemory})!Pipeline {
        const code = port_shaders.indirect_prepass;
        const module = try dev.hal.createShaderModule(.{
            .words = if (@hasField(@TypeOf(code), "spirv")) code.spirv else &.{},
            .words_1_1 = if (@hasField(@TypeOf(code), "spirv_1_1")) code.spirv_1_1 else &.{},
            .dxil = if (@hasField(@TypeOf(code), "dxil")) code.dxil else null,
        });
        errdefer dev.hal.destroyShaderModule(module);
        var group_layout: layout_mod.BindGroupLayout = .{ .object = .init(.bind_group_layout), .device = dev, .entries = &entries };
        group_layout.hal = try dev.hal.createBindGroupLayout(&entries);
        errdefer dev.hal.destroyBindGroupLayout(group_layout.hal.?);
        const groups = [_]*layout_mod.BindGroupLayout{&group_layout};
        const pl = try dev.hal.createPipelineLayout(&groups, @sizeOf(Params));
        errdefer dev.hal.destroyPipelineLayout(pl);
        const pipeline = try dev.hal.createComputePipeline(&module, .{ .name = "main", .index = 0 }, &pl);
        return .{ .module = module, .group_layout = group_layout, .layout = pl, .pipeline = pipeline };
    }

    fn free(_: *Prepass, dev: *Device, s: Scratch, serial: u64) void {
        dev.freeBindGroupLocked(s.group, layout_mod.countsOf(&entries), serial);
        dev.freeBufferLocked(s.buffer.hal.?, serial);
    }

    /// Frees the pipeline and the scratch, once the GPU is idle. Caller holds no lock.
    pub fn deinit(self: *Prepass, dev: *Device) void {
        if (self.scratch) |s| self.free(dev, s, 0);
        if (self.pipeline) |p| {
            dev.hal.destroyComputePipeline(p.pipeline);
            dev.hal.destroyPipelineLayout(p.layout);
            dev.hal.destroyBindGroupLayout(p.group_layout.hal.?);
            dev.hal.destroyShaderModule(p.module);
        }
        self.* = .{};
    }

    /// The scratch as the batches use it: a core buffer struct for the trackers and barriers.
    pub fn buffer(self: *Prepass) *Buffer {
        return &self.scratch.?.buffer;
    }

    /// Records a batch, `jobs` (an iterator with `next`, copied for each round) giving a walk's jobs from the batch's start: the
    /// sources to `copy_src` and the scratch to `copy_dst`, the copies, then each job's dispatch with the scratch as storage (a
    /// barrier before each: every dispatch writes the scratch's one binding). The compute pipeline and group it binds replace the
    /// caller's. Every source is stamped with `serial`.
    pub fn run(self: *Prepass, dev: *Device, cmd: hal.Commands, jobs: anytype, serial: u64) void {
        const scratch = self.buffer();
        var scope: hal.BufferScope = .init(&dev.hal, cmd);
        scope.add(.copy_dst, scratch.tracker.use(.copy_dst), &scratch.hal.?);
        var sources = jobs;
        while (sources.next()) |j| {
            scope.add(.copy_src, j.source.tracker.use(.copy_src), &j.source.hal.?);
            j.source.last_use_serial = serial;
            const cnt = j.count_source orelse continue;
            scope.add(.copy_src, cnt.buffer.tracker.use(.copy_src), &cnt.buffer.hal.?);
            cnt.buffer.last_use_serial = serial;
        }
        // Room for a scope's buffers, as a dispatch's batch has (`translate.zig`).
        var into: hal.Barriers(bind_group_mod.max_bound_textures + 1) = .init(&dev.hal);
        into.addScope(&scope);
        dev.hal.emitBarriers(cmd, &into);
        var copies = jobs;
        while (copies.next()) |j| {
            dev.hal.copyBuffer(cmd, &j.source.hal.?, j.source_offset, &scratch.hal.?, @as(u64, j.params.src) * 4, j.bytes);
            const cnt = j.count_source orelse continue;
            dev.hal.copyBuffer(cmd, &cnt.buffer.hal.?, cnt.offset, &scratch.hal.?, @as(u64, j.params.count_src) * 4, 4);
        }
        const p = &self.pipeline.?;
        dev.hal.bindComputePipeline(cmd, &p.pipeline);
        dev.hal.bindGroup(cmd, true, &p.layout, 0, &self.scratch.?.group);
        var dispatches = jobs;
        while (dispatches.next()) |j| {
            var batch: hal.Barriers(1) = .init(&dev.hal);
            batch.addBuffer(.storage_write_compute, scratch.tracker.use(.storage_write_compute), &scratch.hal.?);
            dev.hal.emitBarriers(cmd, &batch);
            dev.hal.setImmediates(cmd, true, &p.layout, std.mem.asBytes(&j.params));
            dev.hal.dispatch(cmd, (j.params.count + workgroup_size - 1) / workgroup_size, 1, 1);
        }
    }
};

/// The jobs of one render pass: a walk over the commands after its start, up to its end.
pub const PassJobs = struct {
    walk: Walk,
    rest: []const encoder.Command,

    /// The jobs of the pass whose commands follow in `rest`.
    pub fn init(dev: *Device, rest: []const encoder.Command) PassJobs {
        return .{ .walk = .{ .dev = dev }, .rest = rest };
    }

    /// The next job, or null at the pass's end.
    pub fn next(self: *PassJobs) ?Job {
        while (self.rest.len != 0) {
            const command = &self.rest[0];
            self.rest = self.rest[1..];
            if (command.* == .end_render_pass) break;
            if (self.walk.step(command)) |j| return j;
        }
        self.rest = &.{};
        return null;
    }
};

/// One job, as a batch of its own.
pub const OneJob = struct {
    job: ?Job,

    /// The job, then null.
    pub fn next(self: *OneJob) ?Job {
        defer self.job = null;
        return self.job;
    }
};

test "a job's words hold its records read and written, the written ones led by the constants" {
    const draw: Job = .{ .source = undefined, .source_offset = 0, .bytes = 16, .params = .{ .src = 10, .dst = 14, .stride = 4, .kind = 0, .first_instance = 0, .limit = 0, .constants = 2 } };
    try std.testing.expectEqual(@as(u32, 4 + 6), draw.words());
    try std.testing.expectEqual(@as(u64, 56), draw.outOffset());
    const dispatch: Job = .{ .source = undefined, .source_offset = 0, .bytes = 12, .params = .{ .src = 0, .dst = 3, .stride = 3, .kind = 2, .first_instance = 1, .limit = 65535, .constants = 0 } };
    try std.testing.expectEqual(@as(u32, 6), dispatch.words());
    var counted = draw;
    counted.count_source = .{ .buffer = undefined, .offset = 0 };
    counted.params.count_dst = 20;
    try std.testing.expectEqual(@as(u32, 4 + 6 + 2), counted.words());
    try std.testing.expectEqual(@as(u64, 80), counted.countOffset());
    try std.testing.expectEqual(@as(usize, 40), @sizeOf(Params));
}
