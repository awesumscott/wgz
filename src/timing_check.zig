//! A self-check of GPU timestamps that every target runs the same way: one command buffer of three compute passes, the first
//! writing the frame's beginning timestamp, the second a busy dispatch timed with its own `timestamp_writes`, the last the frame's
//! end. The dispatch's interval must be nonzero and at most the frame's. The native tests poll for the result; the web demo
//! logs it from the map callback, which web-smoke reads.
const std = @import("std");
const gpu = @import("gpu.zig");
const wgz_shaders = @import("wgz_shaders");

/// Words the busy dispatch writes: 256 workgroups of 64.
const words = 256 * 64;
const query_count = 4;
const result_bytes = query_count * 8;

/// What one run measured, in GPU nanoseconds.
pub const Verdict = struct {
    /// From the start of the first pass to the end of the last.
    frame_ns: u64,
    /// The timed compute pass.
    compute_ns: u64,

    /// Whether the compute interval is nonzero and inside the frame's.
    pub fn ok(self: Verdict) bool {
        return self.compute_ns > 0 and self.compute_ns <= self.frame_ns;
    }
};

/// One run. It must not move between `start` and its result (the map callback points into it).
pub const ComputeTiming = struct {
    queries: gpu.QuerySet,
    resolve: gpu.Buffer,
    read: gpu.Buffer,
    data: gpu.Buffer,
    period: f32,
    done: std.atomic.Value(bool) = .init(false),
    verdict: Verdict = .{ .frame_ns = 0, .compute_ns = 0 },
    /// Called with the run when its result has arrived (from the map callback).
    on_done: ?*const fn (*ComputeTiming) void = null,

    /// Records and submits the run on a device with `timestamp_query`, and starts reading it back.
    pub fn start(self: *ComputeTiming, device: gpu.Device, queue: gpu.Queue, on_done: ?*const fn (*ComputeTiming) void) gpu.Error!void {
        const queries = try device.createQuerySet(.{ .label = "timing check", .type = .timestamp, .count = query_count });
        errdefer queries.deinit();
        const resolve = try device.createBuffer(.{ .label = "timing check resolve", .size = result_bytes, .usage = .{ .query_resolve = true, .copy_src = true } });
        errdefer resolve.deinit();
        const read = try device.createBuffer(.{ .label = "timing check read", .size = result_bytes, .usage = .{ .map_read = true, .copy_dst = true } });
        errdefer read.deinit();
        const data = try device.createBuffer(.{ .label = "timing check data", .size = words * 4, .usage = .{ .storage = true } });
        errdefer data.deinit();
        self.* = .{ .queries = queries, .resolve = resolve, .read = read, .data = data, .period = queue.timestampPeriod(), .on_done = on_done };

        const module = try device.createShaderModule(.{ .code = wgz_shaders.timing_busy, .label = "timing check" });
        defer module.deinit();
        const pipe = try device.createComputePipeline(.{ .module = module, .entry_point = "main" });
        defer pipe.deinit();
        const layout = pipe.bindGroupLayout(0);
        defer layout.deinit();
        const group = try device.createBindGroup(.{ .layout = layout, .entries = &.{gpu.BindGroupEntry.bufferEntry(0, data, 0, gpu.whole_size)} });
        defer group.deinit();

        const enc = try device.createCommandEncoder(null);
        defer enc.deinit();
        const first = try enc.beginComputePass(.{ .label = "frame start", .timestamp_writes = .{ .query_set = queries, .beginning = 0 } });
        first.end();
        first.deinit();
        const busy = try enc.beginComputePass(.{ .label = "busy", .timestamp_writes = .{ .query_set = queries, .beginning = 2, .end = 3 } });
        busy.setPipeline(pipe);
        busy.setBindGroup(0, group);
        busy.dispatchWorkgroups(words / 64, 1, 1);
        busy.end();
        busy.deinit();
        const last = try enc.beginComputePass(.{ .label = "frame end", .timestamp_writes = .{ .query_set = queries, .end = 1 } });
        last.end();
        last.deinit();
        enc.resolveQuerySet(queries, 0, query_count, resolve, 0);
        enc.copyBufferToBuffer(resolve, 0, read, 0, result_bytes);
        const cb = try enc.finish();
        defer cb.deinit();
        queue.submit(&.{cb});
        read.mapAsync(.{ .read = true }, 0, result_bytes, onMap, self);
    }

    /// Reads the ticks; a failed map leaves the verdict at zero, which is not `ok`.
    fn onMap(status: gpu.MapStatus, ctx: ?*anyopaque) void {
        const self: *ComputeTiming = @ptrCast(@alignCast(ctx.?));
        if (status == .success) if (self.read.mappedRange(u64, 0, query_count)) |ticks| {
            self.verdict = .{ .frame_ns = self.nanoseconds(ticks[0], ticks[1]), .compute_ns = self.nanoseconds(ticks[2], ticks[3]) };
            self.read.unmap();
        };
        self.done.store(true, .release);
        if (self.on_done) |f| f(self);
    }

    /// The span from `begin` to `end` in nanoseconds; one that runs backwards wraps to a huge span, which is not `ok`.
    fn nanoseconds(self: *const ComputeTiming, begin: u64, end: u64) u64 {
        return @intFromFloat(@as(f64, @floatFromInt(end -% begin)) * self.period);
    }

    /// The verdict once the readback has arrived, null while it is on its way.
    pub fn result(self: *const ComputeTiming) ?Verdict {
        return if (self.done.load(.acquire)) self.verdict else null;
    }

    /// Releases the run. Native: call it once the result has arrived (a pending map would call into freed memory).
    pub fn deinit(self: *ComputeTiming) void {
        self.data.deinit();
        self.read.deinit();
        self.resolve.deinit();
        self.queries.deinit();
    }
};
