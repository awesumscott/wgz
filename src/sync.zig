//! Small threading primitives shared by the input queue and the frame loop. They avoid `std.Io`
//! so they work from plain OS threads (window thread, render thread, host threads) with no setup.
const std = @import("std");
const builtin = @import("builtin");

/// Test-and-set spin lock with yielding back-off. Only ever guards a few-instruction critical section.
pub const SpinLock = struct {
    locked: std.atomic.Value(bool) = .init(false),

    /// Acquires the lock.
    pub fn lock(self: *SpinLock) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.Thread.yield() catch {};
    }
    /// Releases the lock.
    pub fn unlock(self: *SpinLock) void {
        self.locked.store(false, .release);
    }
};

/// Fixed-capacity, lock-protected FIFO ring usable from any number of producer and consumer threads.
/// `push` never blocks: when full it rejects the item and counts it in `dropped`.
pub fn BoundedQueue(comptime T: type, comptime capacity: usize) type {
    return struct {
        lock: SpinLock = .{},
        buf: [capacity]T = undefined,
        head: usize = 0,
        len_: usize = 0,
        dropped_: std.atomic.Value(u64) = .init(0),

        const Self = @This();

        /// Appends `item`; returns false (and bumps `dropped`) when the queue is full.
        pub fn push(self: *Self, item: T) bool {
            self.lock.lock();
            defer self.lock.unlock();
            if (self.len_ == capacity) {
                _ = self.dropped_.fetchAdd(1, .monotonic);
                return false;
            }
            self.buf[(self.head + self.len_) % capacity] = item;
            self.len_ += 1;
            return true;
        }
        /// Removes and returns the oldest item, or null when empty.
        pub fn pop(self: *Self) ?T {
            self.lock.lock();
            defer self.lock.unlock();
            if (self.len_ == 0) return null;
            const item = self.buf[self.head];
            self.head = (self.head + 1) % capacity;
            self.len_ -= 1;
            return item;
        }
        /// Moves up to `out.len` items into `out` (oldest first); returns the count.
        pub fn drain(self: *Self, out: []T) usize {
            self.lock.lock();
            defer self.lock.unlock();
            const n = @min(out.len, self.len_);
            for (0..n) |i| out[i] = self.buf[(self.head + i) % capacity];
            self.head = (self.head + n) % capacity;
            self.len_ -= n;
            return n;
        }
        /// Current number of queued items.
        pub fn len(self: *Self) usize {
            self.lock.lock();
            defer self.lock.unlock();
            return self.len_;
        }
        /// Items rejected because the queue was full, since creation.
        pub fn dropped(self: *const Self) u64 {
            return self.dropped_.load(.monotonic);
        }
    };
}

/// Sleeps the calling thread.
pub fn sleepMs(ms: u32) void {
    const io = std.Io.Threaded.global_single_threaded.io();
    io.sleep(.fromMilliseconds(ms), .awake) catch {};
}

extern "env" fn wgz_web_now_ms() f64;

/// Monotonic clock in nanoseconds (the browser's `performance.now()` on wasm, so about microsecond resolution there).
pub fn nowNs() i96 {
    if (comptime builtin.cpu.arch == .wasm32) return @intFromFloat(wgz_web_now_ms() * 1.0e6);
    const io = std.Io.Threaded.global_single_threaded.io();
    return std.Io.Clock.awake.now(io).nanoseconds;
}

test "queue is FIFO and bounded" {
    var q: BoundedQueue(u32, 4) = .{};
    try std.testing.expectEqual(@as(?u32, null), q.pop());
    for (1..5) |i| try std.testing.expect(q.push(@intCast(i)));
    try std.testing.expect(!q.push(99));
    try std.testing.expectEqual(@as(u64, 1), q.dropped());
    try std.testing.expectEqual(@as(usize, 4), q.len());
    try std.testing.expectEqual(@as(?u32, 1), q.pop());
    try std.testing.expect(q.push(5)); // wraps around
    var out: [8]u32 = undefined;
    const n = q.drain(&out);
    try std.testing.expectEqual(@as(usize, 4), n);
    try std.testing.expectEqualSlices(u32, &.{ 2, 3, 4, 5 }, out[0..n]);
    try std.testing.expectEqual(@as(usize, 0), q.len());
}

test "queue survives concurrent producers and a consumer" {
    const Q = BoundedQueue(u32, 64);
    const per = 20000;
    const producers = 3;
    var q: Q = .{};
    var done = std.atomic.Value(u32).init(0);
    const P = struct {
        fn run(qq: *Q, d: *std.atomic.Value(u32), base: u32) void {
            var i: u32 = 0;
            while (i < per) {
                if (qq.push(base + i)) i += 1 else std.Thread.yield() catch {};
            }
            _ = d.fetchAdd(1, .release);
        }
    };
    var threads: [producers]std.Thread = undefined;
    for (&threads, 0..) |*t, k| t.* = try std.Thread.spawn(.{}, P.run, .{ &q, &done, @as(u32, @intCast(k)) * per });
    var seen = [_]u32{0} ** producers;
    var total: usize = 0;
    var last = [_]i64{-1} ** producers;
    while (total < per * producers) {
        if (q.pop()) |v| {
            const k = v / per;
            // per-producer order must be preserved
            try std.testing.expect(@as(i64, v) > last[k]);
            last[k] = v;
            seen[k] += 1;
            total += 1;
        } else if (done.load(.acquire) == producers and q.len() == 0) break else std.Thread.yield() catch {};
    }
    for (threads) |t| t.join();
    try std.testing.expectEqual(@as(usize, per * producers), total);
}
