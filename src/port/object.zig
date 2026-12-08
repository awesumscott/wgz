//! The header every port object starts with, handle casts and reference counting.
//!
//! Every `WGPU*` handle the port hands out points to a Zig struct that has a field `object: Object` and declares
//! `pub const kind: Kind`. Public and internal references share one count and a release that reaches zero destroys at once, which
//! is safe because every user of an object keeps a reference (see `docs/design/vulkan-backend.md`, "Object model").
const std = @import("std");
const builtin = @import("builtin");

/// Whether handles carry a magic number and kind that `cast` checks (Debug builds).
pub const checked = builtin.mode == .debug;

/// What a handle points to.
pub const Kind = enum(u8) { instance, adapter, device, queue, buffer, texture, texture_view, command_encoder, command_buffer, render_pass_encoder, compute_pass_encoder, shader_module, bind_group_layout, pipeline_layout, bind_group, compute_pipeline, render_pipeline, sampler, query_set, surface, window_surface, swapchain };

/// How usable an object is. Calls given anything but `valid` report a validation error naming the argument and do nothing.
pub const State = enum(u8) {
    valid,
    /// Its creation failed validation or ran out of memory; it keeps the descriptor fields its getters return.
    invalid,
    /// `destroy` was called on it.
    destroyed,
};

const live_magic: u32 = 0x57475A4F;
const dead_magic: u32 = 0xDEADC0DE;

/// Test builds only: called with the mutex at the start of every `Mutex.lock`, before the lock is taken, so a test can run another API call at
/// exactly that point (the lock is free there, so the call does not deadlock). The hook must disarm itself while it runs.
pub var lock_hook: if (builtin.is_test) ?*const fn (*const Mutex) void else void = if (builtin.is_test) null else {};

/// Test builds only: called in `Object.tryRetain` between its read of the count and its exchange, so a test can change the count
/// there as another thread would and make the exchange fail. The hook must disarm itself while it runs.
pub var retain_hook: if (builtin.is_test) ?*const fn (*Object) void else void = if (builtin.is_test) null else {};

/// A blocking futex mutex, as `sync.zig`'s (the port is a separate module and cannot import it).
pub const Mutex = struct {
    inner: std.Io.Mutex = .init,

    /// Acquires the lock, sleeping while another thread holds it.
    pub fn lock(self: *Mutex) void {
        if (builtin.is_test) if (lock_hook) |hook| hook(self);
        self.inner.lockUncancelable(std.Io.Threaded.global_single_threaded.io());
    }

    /// Takes the lock if it is free; true when it did.
    pub fn tryLock(self: *Mutex) bool {
        return self.inner.tryLock();
    }

    /// Releases the lock.
    pub fn unlock(self: *Mutex) void {
        self.inner.unlock(std.Io.Threaded.global_single_threaded.io());
    }
};

/// The first field of every port object.
pub const Object = struct {
    refs: std.atomic.Value(u32) = .init(1),
    state_value: std.atomic.Value(State) = .init(.valid),
    magic: if (checked) u32 else void = if (checked) live_magic else {},
    kind: if (checked) Kind else void,

    /// A fresh object with one reference.
    pub fn init(kind: Kind) Object {
        return .{ .kind = if (checked) kind else {} };
    }

    /// The object's state.
    pub fn state(self: *const Object) State {
        return self.state_value.load(.acquire);
    }

    /// Sets the state.
    pub fn setState(self: *Object, s: State) void {
        self.state_value.store(s, .release);
    }

    /// Adds a reference.
    pub fn retain(self: *Object) void {
        const old = self.refs.fetchAdd(1, .monotonic);
        std.debug.assert(old != 0);
    }

    /// Adds a reference unless the count already reached zero (the object is being destroyed); true when it was added.
    pub fn tryRetain(self: *Object) bool {
        var cur = self.refs.load(.monotonic);
        while (cur != 0) {
            if (builtin.is_test) if (retain_hook) |hook| hook(self);
            cur = self.refs.cmpxchgWeak(cur, cur + 1, .acq_rel, .monotonic) orelse return true;
        }
        return false;
    }

    /// Drops a reference; true when it was the last, i.e. the caller must destroy the object.
    pub fn drop(self: *Object) bool {
        const old = self.refs.fetchSub(1, .acq_rel);
        std.debug.assert(old != 0);
        return old == 1;
    }

    /// Marks the object freed so that `cast` panics on a stale handle (Debug builds); call just before freeing it.
    pub fn poison(self: *Object) void {
        if (checked) self.magic = dead_magic;
    }
};

/// The object behind `handle`, a `?*c.struct_WGPUXImpl`. In Debug builds a null, freed or wrong-kind handle panics naming `fn_name`.
pub fn cast(comptime T: type, handle: anytype, comptime fn_name: []const u8) *T {
    const raw: *anyopaque = if (@typeInfo(@TypeOf(handle)) == .optional) handle orelse badHandle(fn_name, "is null") else handle;
    const p: *T = @ptrCast(@alignCast(raw));
    if (checked) {
        if (p.object.magic != live_magic) badHandle(fn_name, if (p.object.magic == dead_magic) "was already freed" else "is not a wgz port object");
        if (p.object.kind != T.kind) badHandle(fn_name, "is the wrong kind of object");
    }
    return p;
}

fn badHandle(comptime fn_name: []const u8, what: []const u8) noreturn {
    std.debug.panic("wgz port: " ++ fn_name ++ ": handle {s}", .{what});
}

/// The C handle of `p`.
pub fn handleOf(comptime H: type, p: anytype) H {
    return @ptrCast(p);
}

/// Adds a reference to `p`.
pub fn retain(p: anytype) void {
    p.object.retain();
}

/// Drops a reference to `p` and destroys it (`T.destroy`) when that was the last.
pub fn release(p: anytype) void {
    const T = @typeInfo(@TypeOf(p)).pointer.child;
    if (p.object.drop()) T.destroy(p);
}

const Probe = struct {
    object: Object,
    destroyed: *bool,

    const kind: Kind = .instance;

    fn destroy(p: *Probe) void {
        p.object.poison();
        p.destroyed.* = true;
    }
};

test "an object starts with one reference and the last release destroys it" {
    var destroyed = false;
    var p: Probe = .{ .object = .init(.instance), .destroyed = &destroyed };
    retain(&p);
    try std.testing.expectEqual(@as(u32, 2), p.object.refs.load(.monotonic));
    release(&p);
    try std.testing.expect(!destroyed);
    release(&p);
    try std.testing.expect(destroyed);
}

test "tryRetain adds a reference to a live object and refuses a dead one" {
    var o: Object = .init(.device);
    try std.testing.expect(o.tryRetain());
    try std.testing.expectEqual(@as(u32, 2), o.refs.load(.monotonic));
    try std.testing.expect(!o.drop());
    try std.testing.expect(o.drop());
    try std.testing.expect(!o.tryRetain());
    try std.testing.expectEqual(@as(u32, 0), o.refs.load(.monotonic));
}

test "tryRetain tries again when another thread changes the count first, and refuses once that thread dropped the last reference" {
    const Race = struct {
        var change: enum { retain, drop_last } = .retain;
        /// Changes the count once, between tryRetain's read and its exchange, as a thread scheduled just then would.
        fn hook(o: *Object) void {
            retain_hook = null;
            switch (change) {
                .retain => o.retain(),
                .drop_last => _ = o.drop(),
            }
        }
    };
    defer retain_hook = null;
    var o: Object = .init(.device);
    retain_hook = Race.hook;
    try std.testing.expect(o.tryRetain());
    try std.testing.expectEqual(@as(u32, 3), o.refs.load(.monotonic));
    _ = o.drop();
    _ = o.drop();
    Race.change = .drop_last;
    retain_hook = Race.hook;
    try std.testing.expect(!o.tryRetain());
    try std.testing.expectEqual(@as(u32, 0), o.refs.load(.monotonic));
}

test "state defaults to valid and is settable" {
    var o: Object = .init(.device);
    try std.testing.expectEqual(State.valid, o.state());
    o.setState(.destroyed);
    try std.testing.expectEqual(State.destroyed, o.state());
}

test "cast returns the object behind a handle of the right kind" {
    var destroyed = false;
    var p: Probe = .{ .object = .init(.instance), .destroyed = &destroyed };
    const handle: ?*anyopaque = &p;
    try std.testing.expect(cast(Probe, handle, "wgpuTest") == &p);
    const H = *align(@alignOf(Probe)) opaque {};
    const typed: ?H = @ptrCast(&p);
    try std.testing.expect(cast(Probe, typed, "wgpuTest") == &p);
    try std.testing.expect(handleOf(?*anyopaque, &p) == handle);
}

test "poison marks a freed object" {
    var destroyed = false;
    var p: Probe = .{ .object = .init(.instance), .destroyed = &destroyed };
    p.object.poison();
    if (checked) try std.testing.expectEqual(dead_magic, p.object.magic);
}

test "the mutex excludes and can be retaken" {
    var m: Mutex = .{};
    m.lock();
    try std.testing.expect(!m.tryLock());
    m.unlock();
    try std.testing.expect(m.tryLock());
    m.unlock();
    m.lock();
    m.unlock();
}
