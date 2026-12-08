//! The bounded FIFO behind `input.InputQueue` (native) and the web host's event queue. It is a ring like `sync.BoundedQueue`,
//! but when full it makes room by superseding stale pointer moves instead of rejecting the newest event: with many simultaneous
//! touches one digitizer report is one move per contact, so a late drain would otherwise lose a `down`, `up` or `cancel` and leave a
//! stuck contact.
//!
//! Policy when a push finds the queue full, in order:
//!  1. Drop every pending plain move (`phase == .move`, `button == .none`) that a later plain move of the same pointer
//!     supersedes, with no other event of that pointer and no non-pointer event (key, text, focus, metrics, preedit) between them. The
//!     later move keeps its place, so each pointer's order is preserved and nothing moves across a key/text/focus/metrics
//!     event; a superseded move simply vanishes. Nothing is coalesced while there is room, so a drain that keeps up sees
//!     every point.
//!  2. Still full: drop the oldest remaining plain move (its pointer loses a position, never a state change).
//!  3. Still full (the queue holds only transitions): the new event is rejected and counted in `dropped`. When it is a
//!     transition (`down`, `up`, `cancel`, `enter`, `leave`, key, text, focus, preedit or metrics) it is also counted in
//!     `lostTransitions`, so a host can tell that a contact may be stuck. That needs more undrained transitions than
//!     `capacity`, which `input.max_contacts` contacts' transitions cannot reach: wgz's own queues hold
//!     `input.transitions_per_contact` per contact.
//! Hover moves and wheel events are not transitions: a wheel is lost by step 3 only.
const std = @import("std");
const sync = @import("sync.zig");
const input = @import("input.zig");

/// Distinct pointer ids one compaction pass tracks (a 1 KiB stack set); a pass over more simply leaves the surplus uncoalesced.
const track_ids = input.max_contacts;

/// True for a pointer move that carries no state change besides position, so a later one of the same pointer replaces it.
fn plainMove(ev: input.InputEvent) bool {
    return switch (ev) {
        .pointer => |p| p.phase == .move and p.button == .none,
        else => false,
    };
}

/// True for an event whose loss changes what the consumer believes (contact start/end, key, focus, ...).
fn isTransition(ev: input.InputEvent) bool {
    return switch (ev) {
        .pointer => |p| switch (p.phase) {
            .down, .up, .cancel, .enter, .leave => true,
            .move, .wheel => false,
        },
        else => true,
    };
}

/// Thread-safe bounded event queue holding up to `capacity` events; see the module header for the overflow policy.
pub fn EventQueue(comptime capacity: usize) type {
    return struct {
        lock: sync.SpinLock = .{},
        buf: [capacity]input.InputEvent = undefined,
        head: usize = 0,
        len_: usize = 0,
        dropped_: u64 = 0,
        lost_: u64 = 0,
        coalesced_: u64 = 0,
        pushed_: u64 = 0,
        /// Woken after every accepted `push` when set, so a consumer that sleeps while idle sees new events at once. Changed
        /// and woken under `lock`, so once `setWaker` or `releaseWaker` returns no push touches the old one.
        waker: std.atomic.Value(?*sync.Waker) = .init(null),

        const Self = @This();

        /// Attaches (or, with null, detaches) the waker `push` wakes. Safe while another thread is pushing: once it returns, no
        /// push wakes the old waker, which its owner may then free.
        pub fn setWaker(self: *Self, w: ?*sync.Waker) void {
            self.lock.lock();
            defer self.lock.unlock();
            self.waker.store(w, .release);
        }

        /// Detaches `w` if it is the waker attached; one another owner attached since stays. As for `setWaker`, once it returns
        /// no push wakes `w`.
        pub fn releaseWaker(self: *Self, w: *sync.Waker) void {
            self.lock.lock();
            defer self.lock.unlock();
            if (self.waker.load(.acquire) == w) self.waker.store(null, .release);
        }

        fn at(self: *Self, i: usize) *input.InputEvent {
            return &self.buf[(self.head + i) % capacity];
        }

        /// Appends `ev`, first making room by the policy in the module header. Returns false when `ev` was rejected.
        pub fn push(self: *Self, ev: input.InputEvent) bool {
            {
                self.lock.lock();
                defer self.lock.unlock();
                self.pushed_ += 1;
                if (self.len_ == capacity) {
                    self.compact();
                    if (self.len_ == capacity) self.evictOldestMove();
                    if (self.len_ == capacity) {
                        self.dropped_ += 1;
                        if (isTransition(ev)) self.lost_ += 1;
                        return false;
                    }
                }
                self.buf[(self.head + self.len_) % capacity] = ev;
                self.len_ += 1;
                // Under the lock, so a waker detached by `setWaker` or `releaseWaker` is never woken after they return.
                if (self.waker.load(.acquire)) |w| w.wake();
            }
            return true;
        }

        /// Drops each pending plain move superseded by a later plain move of the same pointer (step 1 of the policy).
        fn compact(self: *Self) void {
            var remove: [capacity]bool = undefined;
            var seen: [track_ids]u32 = undefined;
            var seen_n: usize = 0;
            var i = self.len_;
            while (i > 0) {
                i -= 1;
                remove[i] = false;
                const ev = self.at(i).*;
                const p = switch (ev) {
                    .pointer => |p| p,
                    else => {
                        seen_n = 0; // a key/text/focus/metrics event: nothing before it merges with anything after it
                        continue;
                    },
                };
                const pos = std.mem.findScalar(u32, seen[0..seen_n], p.id);
                if (plainMove(ev)) {
                    if (pos != null) {
                        remove[i] = true;
                    } else if (seen_n < track_ids) {
                        seen[seen_n] = p.id;
                        seen_n += 1;
                    }
                } else if (pos) |k| {
                    seen_n -= 1;
                    seen[k] = seen[seen_n];
                }
            }
            var kept: usize = 0;
            for (0..self.len_) |j| {
                if (remove[j]) continue;
                if (kept != j) self.at(kept).* = self.at(j).*;
                kept += 1;
            }
            self.coalesced_ += self.len_ - kept;
            self.len_ = kept;
        }

        /// Drops the oldest plain move still queued (step 2 of the policy).
        fn evictOldestMove(self: *Self) void {
            for (0..self.len_) |j| {
                if (!plainMove(self.at(j).*)) continue;
                for (j + 1..self.len_) |k| self.at(k - 1).* = self.at(k).*;
                self.len_ -= 1;
                self.dropped_ += 1;
                return;
            }
        }

        /// Removes and returns the oldest event, or null when empty.
        pub fn pop(self: *Self) ?input.InputEvent {
            self.lock.lock();
            defer self.lock.unlock();
            if (self.len_ == 0) return null;
            const item = self.buf[self.head];
            self.head = (self.head + 1) % capacity;
            self.len_ -= 1;
            return item;
        }

        /// Moves up to `out.len` events into `out` (oldest first); returns the count.
        pub fn drain(self: *Self, out: []input.InputEvent) usize {
            self.lock.lock();
            defer self.lock.unlock();
            const n = @min(out.len, self.len_);
            for (0..n) |i| out[i] = self.buf[(self.head + i) % capacity];
            self.head = (self.head + n) % capacity;
            self.len_ -= n;
            return n;
        }

        /// Current number of queued events.
        pub fn len(self: *Self) usize {
            self.lock.lock();
            defer self.lock.unlock();
            return self.len_;
        }

        /// Events lost for good since creation: rejected pushes plus plain moves evicted to make room.
        pub fn dropped(self: *Self) u64 {
            self.lock.lock();
            defer self.lock.unlock();
            return self.dropped_;
        }

        /// Rejected pushes that were transitions (down, up, cancel, enter, leave, key, text, focus, metrics). Nonzero means a
        /// consumer may now hold a stuck contact or key.
        pub fn lostTransitions(self: *Self) u64 {
            self.lock.lock();
            defer self.lock.unlock();
            return self.lost_;
        }

        /// Events offered to `push` since creation, accepted or not; lets a test wait for asynchronous delivery.
        pub fn pushedTotal(self: *Self) u64 {
            self.lock.lock();
            defer self.lock.unlock();
            return self.pushed_;
        }

        /// Plain moves superseded and removed by a later move of the same pointer since creation (not losses).
        pub fn coalesced(self: *Self) u64 {
            self.lock.lock();
            defer self.lock.unlock();
            return self.coalesced_;
        }
    };
}

fn ptr(id: u32, phase: input.PointerPhase, x: f32) input.InputEvent {
    return .{ .pointer = .{ .id = id, .kind = .touch, .phase = phase, .x = x, .y = 0, .in_contact = phase != .up } };
}

test "max_contacts contacts undrained on the smallest queue the guarantee allows: every transition survives, in order" {
    const T = std.testing;
    const n = input.max_contacts;
    var q: EventQueue(input.transitions_per_contact * n) = .{};
    for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .enter, 0)));
    for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .down, 0)));
    var x: f32 = 1;
    while (x <= 40) : (x += 1) for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .move, x + @as(f32, @floatFromInt(id)) * 1000)));
    for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .up, 41 + @as(f32, @floatFromInt(id)) * 1000)));
    for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .leave, 41 + @as(f32, @floatFromInt(id)) * 1000)));
    try T.expectEqual(@as(u64, 0), q.lostTransitions());
    try T.expect(q.coalesced() + q.dropped() > 0); // the moves really did overflow the queue

    // At exactly this capacity the queue ends holding only transitions: each contact's enter, down, up and leave, in order,
    // the up carrying the contact's last position.
    const order = [_]input.PointerPhase{ .enter, .down, .up, .leave };
    var state: [n]usize = @splat(0);
    while (q.pop()) |e| {
        const p = e.pointer;
        try T.expectEqual(order[state[p.id]], p.phase);
        state[p.id] += 1;
        if (p.phase == .up) try T.expectEqual(41 + @as(f32, @floatFromInt(p.id)) * 1000, p.x);
    }
    for (state) |s| try T.expectEqual(order.len, s);
}

test "a queue kept full of moves keeps every contact's latest position" {
    const T = std.testing;
    var q: EventQueue(256) = .{};
    for (0..80) |id| try T.expect(q.push(ptr(@intCast(id), .down, 0)));
    var x: f32 = 1;
    while (x <= 20) : (x += 1) for (0..80) |id| try T.expect(q.push(ptr(@intCast(id), .move, x))); // 1600 moves into 256 slots
    try T.expect(q.len() <= 256);
    try T.expectEqual(@as(u64, 0), q.dropped());
    var latest: [80]f32 = @splat(0);
    while (q.pop()) |e| latest[e.pointer.id] = e.pointer.x;
    for (latest) |l| try T.expectEqual(@as(f32, 20), l);
}

test "no coalescing while there is room: a drain that keeps up sees every point" {
    const T = std.testing;
    var q: EventQueue(8) = .{};
    for (0..5) |i| try T.expect(q.push(ptr(1, .move, @floatFromInt(i))));
    try T.expectEqual(@as(usize, 5), q.len());
    try T.expectEqual(@as(u64, 0), q.coalesced());
    try T.expectEqual(@as(u64, 5), q.pushedTotal());
}

test "coalescing never crosses another event of the pointer or a non-pointer event" {
    const T = std.testing;
    var q: EventQueue(6) = .{};
    var btn = ptr(1, .move, 2);
    btn.pointer.button = .secondary;
    try T.expect(q.push(ptr(1, .move, 1)));
    try T.expect(q.push(.{ .focus = false })); // barrier
    try T.expect(q.push(ptr(1, .move, 3)));
    try T.expect(q.push(btn)); // button-change move: never merged
    try T.expect(q.push(ptr(1, .move, 4)));
    try T.expect(q.push(ptr(1, .up, 5)));
    // Full and nothing is superseded, so the oldest plain move is evicted for the newcomer.
    try T.expect(q.push(ptr(2, .down, 0)));
    try T.expectEqual(@as(u64, 1), q.dropped());
    try T.expectEqual(@as(u64, 0), q.coalesced());
    try T.expect(q.pop().? == .focus);
    try T.expectEqual(@as(f32, 3), q.pop().?.pointer.x);
    try T.expectEqual(input.Button.secondary, q.pop().?.pointer.button);
    try T.expectEqual(@as(f32, 4), q.pop().?.pointer.x);
    try T.expectEqual(input.PointerPhase.up, q.pop().?.pointer.phase);
    try T.expectEqual(input.PointerPhase.down, q.pop().?.pointer.phase);
}

test "moves on both sides of a focus event: only the later pair merges" {
    const T = std.testing;
    var q: EventQueue(4) = .{};
    try T.expect(q.push(ptr(1, .move, 1)));
    try T.expect(q.push(.{ .focus = true }));
    try T.expect(q.push(ptr(1, .move, 2)));
    try T.expect(q.push(ptr(1, .move, 3)));
    try T.expect(q.push(.{ .text = 'a' }));
    try T.expectEqual(@as(u64, 1), q.coalesced());
    try T.expectEqual(@as(f32, 1), q.pop().?.pointer.x);
    try T.expect(q.pop().? == .focus);
    try T.expectEqual(@as(f32, 3), q.pop().?.pointer.x);
    try T.expect(q.pop().? == .text);
}

test "a queue of only transitions rejects the newest and counts it" {
    const T = std.testing;
    var q: EventQueue(4) = .{};
    for (0..4) |id| try T.expect(q.push(ptr(@intCast(id), .down, 0)));
    try T.expect(!q.push(ptr(9, .down, 0)));
    try T.expect(!q.push(ptr(0, .up, 0)));
    try T.expect(!q.push(.{ .key = .{ .key = .a, .phase = .up } }));
    try T.expectEqual(@as(u64, 3), q.dropped());
    try T.expectEqual(@as(u64, 3), q.lostTransitions());
    // A wheel is lost without being a transition.
    try T.expect(!q.push(ptr(0, .wheel, 0)));
    try T.expectEqual(@as(u64, 4), q.dropped());
    try T.expectEqual(@as(u64, 3), q.lostTransitions());
    // Everything accepted is still there, in order.
    for (0..4) |id| try T.expectEqual(@as(u32, @intCast(id)), q.pop().?.pointer.id);
    try T.expect(q.pop() == null);
}

test "a close request is a transition: ordered after earlier events, counted when lost, and it wakes the waker" {
    const T = std.testing;
    var w: sync.Waker = .{};
    var q: EventQueue(2) = .{ .waker = .init(&w) };
    try T.expect(q.push(.{ .text = 'a' }));
    _ = w.waitMs(0);
    try T.expect(q.push(.close_request));
    try T.expect(w.waitMs(0));
    try T.expect(!q.push(.close_request));
    try T.expectEqual(@as(u64, 1), q.lostTransitions());
    try T.expect(q.pop().? == .text);
    try T.expect(q.pop().? == .close_request);
}

test "a transition evicts an unrelated move rather than being rejected" {
    const T = std.testing;
    var q: EventQueue(3) = .{};
    try T.expect(q.push(ptr(1, .down, 0)));
    try T.expect(q.push(ptr(2, .move, 5)));
    try T.expect(q.push(ptr(3, .move, 6)));
    try T.expect(q.push(ptr(1, .up, 7)));
    try T.expectEqual(@as(u64, 1), q.dropped());
    try T.expectEqual(@as(u64, 0), q.lostTransitions());
    try T.expectEqual(input.PointerPhase.down, q.pop().?.pointer.phase);
    try T.expectEqual(@as(u32, 3), q.pop().?.pointer.id);
    try T.expectEqual(input.PointerPhase.up, q.pop().?.pointer.phase);
}

test "drain and wake behave like the plain queue" {
    const T = std.testing;
    var w: sync.Waker = .{};
    var q: EventQueue(4) = .{};
    q.setWaker(&w);
    try T.expect(!w.waitMs(1));
    try T.expect(q.push(.{ .focus = true }));
    try T.expect(w.waitMs(1));
    try T.expect(q.push(.{ .text = 'x' }));
    var out: [4]input.InputEvent = undefined;
    try T.expectEqual(@as(usize, 2), q.drain(&out));
    try T.expect(out[0] == .focus and out[1] == .text);
    try T.expectEqual(@as(usize, 0), q.len());
}

test "setWaker attaches and detaches the waker while pushes come from another thread" {
    const T = std.testing;
    var w: sync.Waker = .{};
    var q: EventQueue(8) = .{};
    const Pusher = struct {
        fn run(qq: *EventQueue(8)) void {
            for (0..2000) |_| {
                _ = qq.push(.{ .focus = true });
                _ = qq.pop();
            }
        }
    };
    const th = try std.Thread.spawn(.{}, Pusher.run, .{&q});
    for (0..200) |i| q.setWaker(if (i % 2 == 0) &w else null);
    th.join();
    q.setWaker(&w);
    _ = w.waitMs(0);
    try T.expect(q.push(.{ .text = 'x' }));
    try T.expect(w.waitMs(0));
    q.setWaker(null);
    try T.expect(q.push(.{ .text = 'y' }));
    try T.expect(!w.waitMs(0));
}

test "releaseWaker detaches only the waker it names" {
    const T = std.testing;
    var mine: sync.Waker = .{};
    var other: sync.Waker = .{};
    var q: EventQueue(4) = .{};
    q.setWaker(&other);
    q.releaseWaker(&mine); // another owner's waker stays
    try T.expect(q.push(.{ .text = 'a' }));
    try T.expect(other.waitMs(0));
    q.setWaker(&mine);
    q.releaseWaker(&mine);
    try T.expect(q.push(.{ .text = 'b' }));
    try T.expect(!mine.waitMs(0));
    try T.expect(!other.waitMs(0));
}

test "once setWaker or releaseWaker returns, no push still in flight wakes the old waker" {
    const T = std.testing;
    var q: EventQueue(8) = .{};
    var stop: std.atomic.Value(bool) = .init(false);
    const Pusher = struct {
        fn run(qq: *EventQueue(8), s: *std.atomic.Value(bool)) void {
            while (!s.load(.acquire)) {
                _ = qq.push(.{ .focus = true });
                _ = qq.pop();
            }
        }
    };
    var pushers: [3]std.Thread = undefined;
    for (&pushers) |*p| p.* = try std.Thread.spawn(.{}, Pusher.run, .{ &q, &stop });
    defer {
        stop.store(true, .release);
        for (pushers) |p| p.join();
    }
    // A waker detached and then reused for something else (a freed loop's memory) must not be written to afterwards.
    var stale = false;
    for (0..20_000) |i| {
        var w: sync.Waker = .{};
        q.setWaker(&w);
        for (0..i % 32) |_| std.atomic.spinLoopHint();
        if (i % 2 == 0) q.releaseWaker(&w) else q.setWaker(null);
        w.word.store(7, .release);
        for (0..64) |_| std.atomic.spinLoopHint();
        if (w.word.load(.acquire) != 7) stale = true;
    }
    try T.expect(!stale);
}

test "more than max_contacts contacts are still delivered, without the undrained guarantee" {
    const T = std.testing;
    const n = input.max_contacts + 44;
    var q: EventQueue(512) = .{};
    for (0..n) |id| try T.expect(q.push(ptr(@intCast(id), .down, 0)));
    var x: f32 = 1;
    while (x <= 10) : (x += 1) {
        for (0..n) |id| _ = q.push(ptr(@intCast(id), .move, x));
    }
    var downs: usize = 0;
    while (q.pop()) |e| {
        if (e.pointer.phase == .down) downs += 1;
    }
    try T.expectEqual(@as(usize, n), downs);
}

test "baseline: a plain bounded queue loses the ups of 80 contacts that a late drain would have seen" {
    const T = std.testing;
    var q: sync.BoundedQueue(input.InputEvent, 1024) = .{};
    for (0..80) |id| _ = q.push(ptr(@intCast(id), .down, 0));
    for (0..20) |_| for (0..80) |id| {
        _ = q.push(ptr(@intCast(id), .move, 1));
    };
    var ups_lost: usize = 0;
    for (0..80) |id| {
        if (!q.push(ptr(@intCast(id), .up, 2))) ups_lost += 1;
    }
    try T.expectEqual(@as(usize, 80), ups_lost); // every contact stays stuck down
    var e: EventQueue(1024) = .{};
    for (0..80) |id| _ = e.push(ptr(@intCast(id), .down, 0));
    for (0..20) |_| for (0..80) |id| {
        _ = e.push(ptr(@intCast(id), .move, 1));
    };
    for (0..80) |id| try T.expect(e.push(ptr(@intCast(id), .up, 2)));
}
