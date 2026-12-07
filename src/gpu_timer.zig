//! Asynchronous GPU timing with timestamp queries. A small ring of frames, each with a query set, a resolve buffer and a
//! mappable readback buffer, so no frame ever waits for the GPU: results arrive a frame or two (native) after the work was
//! submitted, and when every ring slot is still in flight the new frame simply goes untimed.
//!
//! Per frame, on the thread that owns the device:
//! 1. `beginFrame` (false: this frame is untimed; `nextInterval` then returns null, so the same code runs either way);
//! 2. a `nextInterval()` per timed render or compute pass, passed as the pass descriptor's `timestamp_writes`, and a `scope()`
//!    per span timed inside a pass, ended with `Scope.end` before the pass ends. `scope` needs `timestamp_query_inside_passes`
//!    (`insidePasses`; native tier) and returns null without it, where the spans are timed as passes of their own instead;
//! 3. `endFrame(encoder)` before `finish`, which resolves the queries into the readback buffer;
//! 4. `submitted()` right after `Queue.submit`, which starts the asynchronous map;
//! 5. `collect()` any time later (native: after `Device.poll`/`Instance.processEvents` ran the map callbacks; web: the event loop does).
//!
//! `init` reports false when the device lacks the `timestamp_query` feature (the caller keeps working without timing). The
//! struct must not move after `init` (the map callbacks point into it). Browsers coarsen timestamps (Chrome to 100 us), so
//! short intervals read as 0 there.
const std = @import("std");
const gpu = @import("gpu.zig");

const query_bytes = 8;
const frame_bytes = GpuTimer.max_intervals * 2 * query_bytes;

const State = enum(u8) { idle, recording, encoded, mapping, ready };

const Slot = struct {
    queries: gpu.QuerySet,
    resolve: gpu.Buffer,
    read: gpu.Buffer,
    state: std.atomic.Value(State) = .init(.idle),
    /// Intervals recorded into this slot's frame.
    used: u32 = 0,
    tags: [GpuTimer.max_intervals]u8 = @splat(0),
    /// Order of the frame this slot holds.
    seq: u64 = 0,
};

/// Durations of one timed frame's intervals.
const Timing = struct {
    /// Which timed frame this is (1-based, counts only timed frames).
    frame: u64 = 0,
    /// Valid entries of `ns`.
    count: u32 = 0,
    /// GPU nanoseconds of each interval, in `nextInterval` order.
    ns: [GpuTimer.max_intervals]u64 = @splat(0),
    /// The tag each interval was started with.
    tags: [GpuTimer.max_intervals]u8 = @splat(0),
};

pub const GpuTimer = struct {
    /// Ring depth: frames that may be in flight (recorded, resolving or mapping) before new frames go untimed.
    pub const frames_in_flight = 3;
    /// Intervals (begin/end pairs) one frame can record.
    pub const max_intervals = 64;
    pub const Result = Timing;

    device: gpu.Device,
    queue: gpu.Queue,
    period: f32,
    /// Whether the device has `timestamp_query_inside_passes`, so `scope` times spans inside a pass.
    inside: bool,
    slots: [frames_in_flight]Slot,
    cur: ?u8 = null,
    seq: u64 = 0,
    delivered: u64 = 0,

    /// Creates the ring on `device`. Returns false (and holds nothing) when the device lacks `timestamp_query`.
    /// A true result must be matched by `deinit`.
    pub fn init(self: *GpuTimer, device: gpu.Device, queue: gpu.Queue) gpu.Error!bool {
        if (!device.hasFeature(.timestamp_query)) return false;
        self.* = .{ .device = device, .queue = queue, .period = queue.timestampPeriod(), .inside = device.hasFeature(.timestamp_query_inside_passes), .slots = undefined };
        var made: usize = 0;
        errdefer for (self.slots[0..made]) |s| freeSlot(s);
        while (made < frames_in_flight) : (made += 1) {
            const qs = try device.createQuerySet(.{ .label = "gpu timer", .type = .timestamp, .count = max_intervals * 2 });
            errdefer qs.deinit();
            const resolve = try device.createBuffer(.{ .label = "gpu timer resolve", .size = frame_bytes, .usage = .{ .query_resolve = true, .copy_src = true } });
            errdefer resolve.deinit();
            const readback = try device.createBuffer(.{ .label = "gpu timer read", .size = frame_bytes, .usage = .{ .map_read = true, .copy_dst = true } });
            self.slots[made] = .{ .queries = qs, .resolve = resolve, .read = readback };
        }
        return true;
    }

    fn freeSlot(s: Slot) void {
        s.read.deinit();
        s.resolve.deinit();
        s.queries.deinit();
    }

    /// Releases the ring. Native: waits for pending maps first so no callback outlives the timer.
    pub fn deinit(self: *GpuTimer) void {
        if (!gpu.is_wasm) {
            var spins: u32 = 0;
            while (spins < 1000 and self.anyMapping()) : (spins += 1) _ = self.device.poll(true);
        }
        for (self.slots) |s| freeSlot(s);
    }

    /// Whether a frame's timestamps are still on their way back or waiting for `collect`.
    pub fn pending(self: *const GpuTimer) bool {
        for (&self.slots) |*s| switch (s.state.load(.acquire)) {
            .mapping, .ready => return true,
            else => {},
        };
        return false;
    }

    fn anyMapping(self: *const GpuTimer) bool {
        for (&self.slots) |*s| if (s.state.load(.acquire) == .mapping) return true;
        return false;
    }

    /// Claims an idle ring slot for the frame about to be recorded. False when every slot is still in flight (the frame is untimed).
    pub fn beginFrame(self: *GpuTimer) bool {
        // A frame that never reached `submitted` (an encode error, or a host that submits on its own) gives its slot back.
        if (self.cur) |i| self.slots[i].state.store(.idle, .release);
        self.cur = null;
        for (&self.slots, 0..) |*s, i| if (s.state.load(.acquire) == .idle) {
            s.state.store(.recording, .release);
            s.used = 0;
            self.seq += 1;
            s.seq = self.seq;
            self.cur = @intCast(i);
            return true;
        };
        return false;
    }

    /// Whether `nextInterval` would hand out an interval (the frame is timed and has room).
    pub fn hasInterval(self: *const GpuTimer) bool {
        const i = self.cur orelse return false;
        return self.slots[i].used < max_intervals;
    }

    /// The timestamp writes for the next timed pass of this frame, or null when the frame is untimed or out of intervals.
    /// `tag` comes back with the interval's duration in the `Result`.
    pub fn nextInterval(self: *GpuTimer, tag: u8) ?gpu.PassTimestampWrites {
        const i = self.cur orelse return null;
        const s = &self.slots[i];
        if (s.used >= max_intervals) return null;
        const q = s.used * 2;
        s.tags[s.used] = tag;
        s.used += 1;
        return .{ .query_set = s.queries, .beginning = q, .end = q + 1 };
    }

    /// Whether `scope` can time spans inside a pass: the device has `timestamp_query_inside_passes`.
    pub fn insidePasses(self: *const GpuTimer) bool {
        return self.inside;
    }

    /// A span being timed inside a pass, from `scope`.
    pub const Scope = struct {
        query_set: gpu.QuerySet,
        end_index: u32,

        /// Writes the span's end. `pass` is the `gpu.RenderPass` or `gpu.ComputePass` the scope began in, still open.
        pub fn end(self: Scope, pass: anytype) void {
            pass.writeTimestamp(self.query_set, self.end_index);
        }
    };

    /// Starts timing a span inside `pass` (a `gpu.RenderPass` or `gpu.ComputePass`) from this point; its duration comes back in
    /// the `Result` with `tag`, in order with the intervals of `nextInterval`. Null when the frame is untimed or out of intervals,
    /// or when the device lacks `timestamp_query_inside_passes` (`insidePasses`), which leaves timing whole passes.
    pub fn scope(self: *GpuTimer, pass: anytype, tag: u8) ?Scope {
        if (!self.inside) return null;
        const w = self.nextInterval(tag) orelse return null;
        pass.writeTimestamp(w.query_set, w.beginning.?);
        return .{ .query_set = w.query_set, .end_index = w.end.? };
    }

    /// Resolves this frame's queries into the readback buffer. Call before `CommandEncoder.finish`.
    pub fn endFrame(self: *GpuTimer, enc: gpu.CommandEncoder) void {
        const i = self.cur orelse return;
        const s = &self.slots[i];
        if (s.used == 0) {
            s.state.store(.idle, .release);
            self.cur = null;
            return;
        }
        const bytes = @as(u64, s.used) * 2 * query_bytes;
        enc.resolveQuerySet(s.queries, 0, s.used * 2, s.resolve, 0);
        enc.copyBufferToBuffer(s.resolve, 0, s.read, 0, bytes);
        s.state.store(.encoded, .release);
    }

    /// Starts the asynchronous readback of the frame just submitted. Call right after `Queue.submit`.
    pub fn submitted(self: *GpuTimer) void {
        const i = self.cur orelse return;
        self.cur = null;
        const s = &self.slots[i];
        if (s.state.load(.acquire) != .encoded) return;
        s.state.store(.mapping, .release);
        s.read.mapAsync(.{ .read = true }, 0, @as(usize, s.used) * 2 * query_bytes, onMap, s);
    }

    fn onMap(status: gpu.MapStatus, ctx: ?*anyopaque) void {
        const s: *Slot = @ptrCast(@alignCast(ctx.?));
        // A failed or cancelled map leaves the buffer unmapped: the slot is free again.
        s.state.store(if (status == .success) .ready else .idle, .release);
    }

    /// The newest finished frame's interval durations, or null when none finished since the last call. Older finished
    /// frames are dropped. Never blocks.
    pub fn collect(self: *GpuTimer) ?Timing {
        var best: ?*Slot = null;
        for (&self.slots) |*s| if (s.state.load(.acquire) == .ready) {
            if (best == null or s.seq > best.?.seq) best = s;
        };
        var out: ?Timing = null;
        for (&self.slots) |*s| {
            if (s.state.load(.acquire) != .ready) continue;
            if (s == best.? and s.seq > self.delivered) out = self.readTicks(s);
            s.read.unmap();
            s.state.store(.idle, .release);
        }
        if (out) |r| self.delivered = r.frame;
        return out;
    }

    fn readTicks(self: *GpuTimer, s: *Slot) ?Timing {
        const ticks = s.read.mappedRange(u64, 0, s.used * 2) orelse return null;
        var r: Timing = .{ .frame = s.seq, .count = s.used };
        for (0..s.used) |i| {
            const dt = elapsedTicks(ticks[2 * i], ticks[2 * i + 1]);
            r.ns[i] = @intFromFloat(@as(f64, @floatFromInt(dt)) * self.period);
            r.tags[i] = s.tags[i];
        }
        return r;
    }
};

/// The ticks from `begin` to `end`. A timestamp counter wraps to zero past its width (Vulkan's `timestampValidBits`, 36 to 64, with
/// the bits above zero), which no WebGPU API reports. An `end` below `begin` is a wrap when the interval modulo 2^w is under half of
/// 2^w, w being `begin`'s bit length: an interval that straddles the wrap and is shorter than half of it starts in the counter's
/// top half, where `begin`'s bit length is the counter's width (about 30 minutes on a 36-bit, 52 ns counter). Anything else that
/// runs backwards is a glitch and counts as 0.
fn elapsedTicks(begin: u64, end: u64) u64 {
    if (end >= begin) return end - begin;
    const width: u7 = 64 - @as(u7, @clz(begin));
    const mask: u64 = if (width == 64) std.math.maxInt(u64) else (@as(u64, 1) << @intCast(width)) - 1;
    const dt = (end -% begin) & mask;
    return if (dt <= mask >> 1) dt else 0;
}

test "an interval is end minus begin, across a wrap of the timestamp's valid bits, and 0 when it runs backwards" {
    const t = std.testing;
    try t.expectEqual(@as(u64, 150), elapsedTicks(1000, 1150));
    try t.expectEqual(@as(u64, 0), elapsedTicks(7, 7));
    // A 36-bit counter (the Arc's) wraps: the interval straddles 2^36.
    const top36 = (@as(u64, 1) << 36) - 100;
    try t.expectEqual(@as(u64, 150), elapsedTicks(top36, 50));
    // A full 64-bit counter wraps as plain modular arithmetic.
    try t.expectEqual(@as(u64, 10), elapsedTicks(std.math.maxInt(u64) - 4, 5));
    // A backwards step that is no wrap (begin far below the top of its bit length) is a glitch: 0, as before.
    try t.expectEqual(@as(u64, 0), elapsedTicks(1_000_000, 999_990));
    try t.expectEqual(@as(u64, 0), elapsedTicks(@as(u64, 1) << 40, (@as(u64, 1) << 40) - 1));
    try t.expectEqual(@as(u64, 0), elapsedTicks(1, 0));
}
