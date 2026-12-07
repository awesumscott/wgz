//! Small threading primitives shared by the input queue and the frame loop. `SpinLock`, `Waker` and `BoundedQueue` avoid
//! `std.Io` setup so they work from plain OS threads (window thread, render thread, host threads) with nothing to initialise.
//! On single-threaded targets (`builtin.single_threaded`, and wasm32 where threads are unavailable) the same API compiles to
//! plain single-thread code: locks are no-ops, a `Waker` only remembers a pending wake and never sleeps, and the queue's
//! drop counter is a plain integer (wasm32 has no 64-bit atomics). One queue type can therefore serve desktop and web.
const std = @import("std");
const builtin = @import("builtin");

/// True where nothing can run concurrently or sleep (single-threaded builds, wasm32).
const single = builtin.single_threaded or builtin.target.cpu.arch == .wasm32;

/// Test-and-set spin lock with yielding back-off. Only ever guards a few-instruction critical section.
/// A no-op on single-threaded targets (wasm), where nothing can contend.
pub const SpinLock = if (single) struct {
    /// No-op: one thread.
    pub fn lock(_: *@This()) void {}
    /// No-op.
    pub fn unlock(_: *@This()) void {}
} else struct {
    locked: std.atomic.Value(bool) = .init(false),

    /// Acquires the lock.
    pub fn lock(self: *@This()) void {
        while (self.locked.cmpxchgWeak(false, true, .acquire, .monotonic) != null) std.Thread.yield() catch {};
    }
    /// Releases the lock.
    pub fn unlock(self: *@This()) void {
        self.locked.store(false, .release);
    }
};

/// Blocking futex mutex: an uncontended acquire is one compare-exchange, a contended one parks the thread instead of burning a core.
/// The right lock for sections that can run long (allocation, copying) or that threads of different priority share; a no-op on
/// single-threaded targets (wasm), where nothing can contend. Not recursive.
pub const Mutex = if (single) struct {
    /// No-op: one thread.
    pub fn lock(_: *@This()) void {}
    /// No-op.
    pub fn unlock(_: *@This()) void {}
} else struct {
    mutex: std.Io.Mutex = .init,

    /// Acquires the lock, sleeping while another thread holds it.
    pub fn lock(self: *@This()) void {
        self.mutex.lockUncancelable(std.Io.Threaded.global_single_threaded.io());
    }
    /// Releases the lock.
    pub fn unlock(self: *@This()) void {
        self.mutex.unlock(std.Io.Threaded.global_single_threaded.io());
    }
};

/// Cross-thread wake-up for a thread that sleeps until there is work: `wake` from any thread, `waitMs` on the sleeper.
/// A wake that lands before the wait is not lost (the next wait returns at once); wakes coalesce into one.
/// On single-threaded targets (wasm) nothing can sleep: `wake` records a pending wake and `waitMs` returns at once,
/// reporting (and consuming) it.
pub const Waker = if (single) struct {
    pending: bool = false,

    /// Records a wake for the next `waitMs`; repeated wakes coalesce.
    pub fn wake(self: *@This()) void {
        self.pending = true;
    }
    /// Returns whether a wake was pending, consuming it; never sleeps.
    pub fn waitMs(self: *@This(), _: u32) bool {
        const p = self.pending;
        self.pending = false;
        return p;
    }
    /// As `waitMs`, for a timeout in nanoseconds.
    pub fn waitNs(self: *@This(), _: u64) bool {
        return self.waitMs(0);
    }
} else struct {
    word: std.atomic.Value(u32) = .init(0),

    /// Wakes the waiter, or makes its next `waitMs` return immediately. Safe from any thread.
    pub fn wake(self: *@This()) void {
        if (self.word.swap(1, .release) == 1) return;
        std.Io.Threaded.global_single_threaded.io().futexWake(u32, &self.word.raw, 1);
    }

    /// Blocks until woken or until `ms` milliseconds have passed; returns whether a wake was consumed. Single sleeper only.
    pub fn waitMs(self: *@This(), ms: u32) bool {
        return self.waitNs(@as(u64, ms) * 1_000_000);
    }

    /// As `waitMs`, for a timeout in nanoseconds. A futex wait may return early without a wake (Windows waits in whole
    /// milliseconds and may end a timer tick early), so it waits again for what remains: a `false` return means the whole
    /// timeout has passed, which a poll interval paced by it relies on.
    pub fn waitNs(self: *@This(), ns: u64) bool {
        if (self.word.swap(0, .acquire) == 1) return true;
        const io = std.Io.Threaded.global_single_threaded.io();
        const deadline = nowNs() + ns;
        while (true) {
            const left = deadline - nowNs();
            if (left <= 0) return false;
            io.futexWaitTimeout(u32, &self.word.raw, 0, .{ .duration = .{ .raw = .fromNanoseconds(@intCast(left)), .clock = .awake } }) catch {};
            if (self.word.swap(0, .acquire) == 1) return true;
        }
    }
};

/// Fixed-capacity, lock-protected FIFO ring usable from any number of producer and consumer threads.
/// `push` never blocks: when full it rejects the item and counts it in `dropped`. Same API on every target (see the module header
/// for the single-threaded behaviour).
pub fn BoundedQueue(comptime T: type, comptime capacity: usize) type {
    return struct {
        lock: SpinLock = .{},
        buf: [capacity]T = undefined,
        head: usize = 0,
        len_: usize = 0,
        dropped_: if (single) u64 else std.atomic.Value(u64) = if (single) 0 else .init(0),
        /// Woken after every accepted `push` when set, so a consumer that sleeps while idle sees new items at once.
        waker: ?*Waker = null,

        const Self = @This();

        /// Appends `item`; returns false (and bumps `dropped`) when the queue is full.
        pub fn push(self: *Self, item: T) bool {
            {
                self.lock.lock();
                defer self.lock.unlock();
                if (self.len_ == capacity) {
                    if (single) self.dropped_ += 1 else _ = self.dropped_.fetchAdd(1, .monotonic);
                    return false;
                }
                self.buf[(self.head + self.len_) % capacity] = item;
                self.len_ += 1;
            }
            if (self.waker) |w| w.wake();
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
            return if (single) self.dropped_ else self.dropped_.load(.monotonic);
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
    if (comptime builtin.target.cpu.arch == .wasm32) return @intFromFloat(wgz_web_now_ms() * 1.0e6);
    const io = std.Io.Threaded.global_single_threaded.io();
    return std.Io.Clock.awake.now(io).nanoseconds;
}

test "waker: waitNs honours a timeout below a millisecond and a wake before it" {
    var w: Waker = .{};
    const t0 = nowNs();
    try std.testing.expect(!w.waitNs(2_500_000));
    if (!single) try std.testing.expect(nowNs() - t0 >= 2_000_000);
    w.wake();
    try std.testing.expect(w.waitNs(1_000_000_000));
}

test "waker: a wake before the wait is kept, a wait without one times out, another thread wakes a sleeper" {
    var w: Waker = .{};
    try std.testing.expect(!w.waitMs(5));
    w.wake();
    w.wake();
    try std.testing.expect(w.waitMs(1000));
    try std.testing.expect(!w.waitMs(5));
    const T = struct {
        fn run(ww: *Waker) void {
            sleepMs(20);
            ww.wake();
        }
    };
    const t0 = nowNs();
    const th = try std.Thread.spawn(.{}, T.run, .{&w});
    try std.testing.expect(w.waitMs(5000));
    th.join();
    try std.testing.expect(nowNs() - t0 < 2_000_000_000);
}

test "queue push wakes the attached waker" {
    var w: Waker = .{};
    var q: BoundedQueue(u32, 2) = .{ .waker = &w };
    try std.testing.expect(!w.waitMs(1));
    try std.testing.expect(q.push(1));
    try std.testing.expect(w.waitMs(1));
    try std.testing.expect(q.push(2));
    try std.testing.expect(!q.push(3)); // full: rejected, no wake
    _ = w.waitMs(1);
    try std.testing.expect(!q.push(4));
    try std.testing.expect(!w.waitMs(1));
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
    var seen: [producers]u32 = @splat(0);
    var total: usize = 0;
    var last: [producers]i64 = @splat(-1);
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

/// Process CPU time (Linux only; 0 elsewhere): spinning shows up here as time that did no work.
pub fn cpuNs() i96 {
    if (builtin.target.os.tag != .linux) return 0;
    var ts: std.os.linux.timespec = undefined;
    if (std.os.linux.clock_gettime(.PROCESS_CPUTIME_ID, &ts) != 0) return 0;
    return @as(i96, ts.sec) * 1_000_000_000 + ts.nsec;
}

test "mutex excludes concurrent increments" {
    if (single) return error.SkipZigTest;
    const T = struct {
        m: Mutex = .{},
        n: u64 = 0,
        fn run(self: *@This()) void {
            for (0..20000) |_| {
                self.m.lock();
                self.n += 1;
                self.m.unlock();
            }
        }
    };
    var s: T = .{};
    var th: [4]std.Thread = undefined;
    for (&th) |*x| x.* = try std.Thread.spawn(.{}, T.run, .{&s});
    for (th) |x| x.join();
    try std.testing.expectEqual(@as(u64, 80000), s.n);
}

/// Contention bench: `threads` threads each take the lock `iters` times and spin `work` dependent operations inside it, every
/// `long_every`-th time holding `long_work` instead (a stand-in for a buffer growth). Returns wall and process CPU time.
fn benchLock(comptime L: type, threads: usize, iters: usize, work: usize, long_every: usize, long_work: usize) !struct { wall_ns: i96, cpu_ns: i96 } {
    const B = struct {
        l: L = .{},
        n: u64 = 0,
        iters: usize,
        work: usize,
        long_every: usize,
        long_work: usize,
        fn spin(k: usize, seed: u64) u64 {
            var x = seed;
            for (0..k) |_| x = x *% 6364136223846793005 +% 1442695040888963407;
            return x;
        }
        fn run(self: *@This()) void {
            var sink: u64 = 0;
            for (0..self.iters) |i| {
                self.l.lock();
                self.n += 1;
                sink +%= spin(if (self.long_every != 0 and i % self.long_every == 0) self.long_work else self.work, self.n);
                self.l.unlock();
            }
            std.mem.doNotOptimizeAway(sink);
        }
    };
    var b: B = .{ .iters = iters, .work = work, .long_every = long_every, .long_work = long_work };
    const ths = try std.testing.allocator.alloc(std.Thread, threads);
    defer std.testing.allocator.free(ths);
    const t0 = nowNs();
    const c0 = cpuNs();
    for (ths) |*x| x.* = try std.Thread.spawn(.{}, B.run, .{&b});
    for (ths) |x| x.join();
    const dt = nowNs() - t0;
    try std.testing.expectEqual(@as(u64, threads * iters), b.n);
    return .{ .wall_ns = dt, .cpu_ns = cpuNs() - c0 };
}

test "bench: spin lock against futex mutex (4 threads, 32 threads oversubscribed, long holds)" {
    if (single) return error.SkipZigTest;
    const cases = [_]struct { name: []const u8, threads: usize, iters: usize, work: usize, long_every: usize, long_work: usize }{
        .{ .name = "4 threads, tiny section", .threads = 4, .iters = 200_000, .work = 2, .long_every = 0, .long_work = 0 },
        .{ .name = "32 threads (2x cores), tiny section", .threads = 32, .iters = 50_000, .work = 2, .long_every = 0, .long_work = 0 },
        .{ .name = "4 threads, 1 in 100 holds ~50 us", .threads = 4, .iters = 20_000, .work = 2, .long_every = 100, .long_work = 30_000 },
        .{ .name = "32 threads, 1 in 100 holds ~50 us", .threads = 32, .iters = 4_000, .work = 2, .long_every = 100, .long_work = 30_000 },
    };
    for (cases) |c| {
        const spin = try benchLock(SpinLock, c.threads, c.iters, c.work, c.long_every, c.long_work);
        const mtx = try benchLock(Mutex, c.threads, c.iters, c.work, c.long_every, c.long_work);
        std.debug.print("\nlock bench ({s}) {s}: spin {d} ms wall / {d} ms cpu, mutex {d} ms wall / {d} ms cpu\n", .{ @tagName(builtin.mode), c.name, @divTrunc(spin.wall_ns, 1_000_000), @divTrunc(spin.cpu_ns, 1_000_000), @divTrunc(mtx.wall_ns, 1_000_000), @divTrunc(mtx.cpu_ns, 1_000_000) });
    }
}
