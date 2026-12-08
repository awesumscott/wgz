//! The Android activity's lifecycle as a pure state machine (`docs/design/android.md`, "Window, input and lifecycle"). Both
//! consumer shapes drive it: the standalone `android.HostWindow` from `NativeActivity`'s callbacks, and the embedded shape (W6)
//! from its host's. Each callback is a `Callback`; `Machine.step` updates the state and answers the `Action`s the host performs,
//! in order, before the callback returns.
//!
//! The rule it keeps: the app's frame loop renders (a surface over the window, the loop running) exactly while the app has
//! attached a loop, the activity has a window and it is not destroyed. A window the system destroys has its surface dropped
//! (the loop stopped first) inside `onNativeWindowDestroyed`, which must not return while anything renders to it; the device and
//! everything on it stay, and the next window gets a new surface. A second window that arrives before the first is destroyed
//! takes over at once. Started, resumed and paused change nothing about rendering: a paused activity in a split screen is still
//! seen, and a stopped one loses its window anyway. Low memory is recorded and has no action yet.
const std = @import("std");
const input = @import("wgz_input");

/// An `ANativeWindow*`, opaque here.
pub const Window = *anyopaque;

/// What the system said, one `NativeActivity` callback each (`attach` and `detach` are the app's).
pub const Callback = union(enum) {
    start,
    resumed,
    paused,
    stop,
    /// The activity is finishing (`onDestroy`).
    destroy,
    window_created: Window,
    window_resized: Window,
    window_redraw: Window,
    window_destroyed: Window,
    focus: bool,
    /// The window's content area or insets may have changed (`onContentRectChanged`): `Metrics.safe`.
    content_rect,
    config_changed,
    low_memory,
    /// The app attached its frame loop (`HostWindow.withLoop`, `ChildSurface.attachLoop`).
    attach,
    /// The app detached it.
    detach,
};

/// What the host does for a callback, in order.
pub const Action = union(enum) {
    /// Stop the frame loop, drop the surface over the window and release the reference `make_surface` took.
    drop_surface: Window,
    /// Take a reference on the window, make a surface over it and start the frame loop on it.
    make_surface: Window,
    /// Publish the window's metrics (its size, density, refresh interval and safe area now) to the app and the loop.
    metrics: Window,
    /// The window is gone: publish 0 x 0 metrics.
    metrics_gone,
    /// The system wants the window redrawn: the loop owes a frame.
    invalidate,
    /// Keyboard focus changed.
    focus: bool,
    /// The activity is finishing: the app should return from its main.
    close_request,
};

/// The actions of one step; no callback needs more than `capacity`.
pub const Actions = struct {
    /// The most actions one step answers (a window replacing another: drop, metrics, make).
    pub const capacity = 3;
    buf: [capacity]Action = undefined,
    len: usize = 0,

    fn add(self: *Actions, a: Action) void {
        self.buf[self.len] = a;
        self.len += 1;
    }

    /// The actions, in the order to perform them.
    pub fn slice(self: *const Actions) []const Action {
        return self.buf[0..self.len];
    }
};

/// The activity's state as the callbacks left it.
pub const Machine = struct {
    /// The window the system gave the activity and has not destroyed.
    window: ?Window = null,
    /// The window the app's surface is over, if any: always `window`.
    surface: ?Window = null,
    /// Whether the app has attached a frame loop.
    attached: bool = false,
    started: bool = false,
    resumed: bool = false,
    focused: bool = false,
    /// Low memory was reported since the last start.
    low_memory: bool = false,
    /// `onDestroy` came: nothing renders again and the app is asked to return.
    destroyed: bool = false,

    /// Takes `cb` and answers what to do about it.
    pub fn step(self: *Machine, cb: Callback) Actions {
        var out: Actions = .{};
        if (self.destroyed) return out; // the app's late `detach` included: the surface is already gone
        switch (cb) {
            .start => {
                self.started = true;
                self.low_memory = false;
            },
            .stop => self.started = false,
            .resumed => self.resumed = true,
            .paused => self.resumed = false,
            .focus => |f| if (f != self.focused) {
                self.focused = f;
                out.add(.{ .focus = f });
            },
            .low_memory => self.low_memory = true,
            .window_created => |w| {
                if (self.window == w) {
                    out.add(.{ .metrics = w });
                    return out;
                }
                if (self.surface) |old| {
                    out.add(.{ .drop_surface = old });
                    self.surface = null;
                }
                self.window = w;
                out.add(.{ .metrics = w });
                self.render(&out);
            },
            .window_resized => |w| if (self.window == w) out.add(.{ .metrics = w }),
            .window_redraw => |w| if (self.surface == w) out.add(.invalidate),
            .window_destroyed => |w| {
                if (self.surface == w) {
                    out.add(.{ .drop_surface = w });
                    self.surface = null;
                }
                if (self.window == w) {
                    self.window = null;
                    out.add(.metrics_gone);
                }
            },
            .content_rect, .config_changed => if (self.window) |w| out.add(.{ .metrics = w }),
            .attach => if (!self.attached) {
                self.attached = true;
                self.render(&out);
            },
            .detach => {
                self.attached = false;
                if (self.surface) |s| {
                    out.add(.{ .drop_surface = s });
                    self.surface = null;
                }
            },
            .destroy => {
                if (self.surface) |s| {
                    out.add(.{ .drop_surface = s });
                    self.surface = null;
                }
                self.destroyed = true;
                out.add(.close_request);
            },
        }
        return out;
    }

    /// Makes the surface over the window when the app has a loop and there is none yet.
    fn render(self: *Machine, out: *Actions) void {
        const w = self.window orelse return;
        if (!self.attached or self.surface != null) return;
        self.surface = w;
        out.add(.{ .make_surface = w });
    }

    /// Whether the app renders now: it has attached a loop, there is a window, and the activity is not destroyed.
    pub fn rendering(self: *const Machine) bool {
        return self.surface != null;
    }
};

/// `Metrics.safe` of a `w` x `h` window under `insets` (left, top, right, bottom: the system bars and display cutout over it, in
/// pixels): the area inside them, empty when they cover the window.
pub fn safeRect(insets: [4]i32, w: u32, h: u32) input.Rect {
    const left: f32 = @floatFromInt(@max(0, insets[0]));
    const top: f32 = @floatFromInt(@max(0, insets[1]));
    const right: f32 = @floatFromInt(@max(0, insets[2]));
    const bottom: f32 = @floatFromInt(@max(0, insets[3]));
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(h);
    return .{ .x = @min(left, fw), .y = @min(top, fh), .width = @max(0, fw - left - right), .height = @max(0, fh - top - bottom) };
}

// ---------------------------------------------------------------- tests

test "the safe area is the window inside its insets, and empty when they cover it" {
    // A phone in portrait: status bar and navigation bar.
    try testing.expectEqual(input.Rect{ .y = 63, .width = 1080, .height = 2400 - 63 - 63 }, safeRect(.{ 0, 63, 0, 63 }, 1080, 2400));
    // Landscape with the cutout on the left.
    try testing.expectEqual(input.Rect{ .x = 136, .y = 63, .width = 2400 - 136 - 126, .height = 1080 - 63 }, safeRect(.{ 136, 63, 126, 0 }, 2400, 1080));
    try testing.expectEqual(input.Rect{ .x = 100, .y = 100, .width = 0, .height = 0 }, safeRect(.{ 300, 300, 300, 300 }, 100, 100));
    try testing.expectEqual(input.Rect{ .width = 640, .height = 480 }, safeRect(.{ -5, 0, 0, 0 }, 640, 480));
}

const testing = std.testing;

const win_a: Window = @ptrFromInt(0xA000);
const win_b: Window = @ptrFromInt(0xB000);

/// A host as the machine's actions drive it, checking each against what the system allows: a surface is made only over a window
/// the system has given and not destroyed, one at a time, and dropped only when it exists.
const SimHost = struct {
    /// The windows the system has created and not destroyed.
    alive_a: bool = false,
    alive_b: bool = false,
    surface: ?Window = null,
    made: usize = 0,
    dropped: usize = 0,
    close_requests: usize = 0,
    gone: usize = 0,

    fn alive(self: *const SimHost, w: Window) bool {
        return if (w == win_a) self.alive_a else self.alive_b;
    }

    fn setAlive(self: *SimHost, w: Window, v: bool) void {
        if (w == win_a) self.alive_a = v else self.alive_b = v;
    }

    /// Runs `cb` through `m` as the system would deliver it, and checks the actions and the state after them.
    fn deliver(self: *SimHost, m: *Machine, cb: Callback) !void {
        // A window the system creates is alive during its callback; a destroyed one stays usable until the callback returns.
        if (cb == .window_created) self.setAlive(cb.window_created, true);
        const actions = m.step(cb);
        for (actions.slice()) |a| switch (a) {
            .make_surface => |w| {
                try testing.expect(self.surface == null);
                try testing.expect(self.alive(w));
                self.surface = w;
                self.made += 1;
            },
            .drop_surface => |w| {
                try testing.expectEqual(@as(?Window, w), self.surface);
                self.surface = null;
                self.dropped += 1;
            },
            .metrics => |w| try testing.expect(self.alive(w)),
            .metrics_gone => self.gone += 1,
            .invalidate => try testing.expect(self.surface != null),
            .focus => {},
            .close_request => self.close_requests += 1,
        };
        if (cb == .window_destroyed) {
            // `onNativeWindowDestroyed` returns: nothing renders to that window any more.
            try testing.expect(self.surface != cb.window_destroyed);
            self.setAlive(cb.window_destroyed, false);
        }
        try testing.expectEqual(self.surface, m.surface);
        if (m.surface) |s| try testing.expect(self.alive(s) and m.window == s);
        try testing.expectEqual(m.attached and m.window != null and !m.destroyed, m.rendering());
        try testing.expect(self.close_requests == @intFromBool(m.destroyed));
        if (m.destroyed) try testing.expect(self.surface == null);
    }
};

const every_callback = [_]Callback{
    .start,                      .resumed,                       .paused,                        .stop,
    .destroy,                    .{ .window_created = win_a },   .{ .window_created = win_b },   .{ .window_resized = win_a },
    .{ .window_redraw = win_a }, .{ .window_destroyed = win_a }, .{ .window_destroyed = win_b }, .{ .focus = true },
    .{ .focus = false },         .config_changed,                .low_memory,                    .attach,
    .detach,                     .content_rect,
};

/// A sequence of `len` callbacks whose delivery failed, and the error it failed with.
fn Failing(comptime len: usize) type {
    return struct { order: [len]Callback, err: anyerror };
}

/// Delivers every sequence of `len` callbacks drawn from `alphabet` to a new machine and host; the first that fails, or null.
fn firstFailingOrder(alphabet: []const Callback, comptime len: usize) ?Failing(len) {
    var idx: [len]usize = @splat(0);
    while (true) {
        var m: Machine = .{};
        var h: SimHost = .{};
        var order: [len]Callback = undefined;
        for (&order, idx) |*o, i| o.* = alphabet[i];
        for (order) |cb| h.deliver(&m, cb) catch |e| return .{ .order = order, .err = e };
        var k: usize = 0;
        while (k < len) : (k += 1) {
            idx[k] += 1;
            if (idx[k] < alphabet.len) break;
            idx[k] = 0;
        }
        if (k == len) return null;
    }
}

/// Fails, naming the order and its error, unless every sequence of `len` callbacks drawn from `alphabet` is delivered.
fn everyOrder(alphabet: []const Callback, comptime len: usize) !void {
    try testing.expectEqual(@as(?Failing(len), null), firstFailingOrder(alphabet, len));
}

test "under every order of four callbacks, nothing renders to a window that is not the activity's, and the surface follows the rule" {
    try everyOrder(&every_callback, 4);
}

test "under every order of six window, attach and destroy callbacks the same holds" {
    const windowing = [_]Callback{ .{ .window_created = win_a }, .{ .window_created = win_b }, .{ .window_destroyed = win_a }, .{ .window_destroyed = win_b }, .attach, .detach, .destroy, .resumed };
    try everyOrder(&windowing, 6);
}

fn expectActions(want: []const Action, got: Actions) !void {
    try testing.expectEqualSlices(Action, want, got.slice());
}

test "a window destroyed while rendering drops its surface inside the callback, and the next window gets a new one" {
    var m: Machine = .{};
    try expectActions(&.{}, m.step(.start));
    try expectActions(&.{}, m.step(.resumed));
    try expectActions(&.{.{ .metrics = win_a }}, m.step(.{ .window_created = win_a }));
    try expectActions(&.{.{ .make_surface = win_a }}, m.step(.attach));
    // HOME: paused, the window goes, stopped. The app keeps its device: no action touches it.
    try expectActions(&.{}, m.step(.paused));
    try expectActions(&.{ .{ .drop_surface = win_a }, .metrics_gone }, m.step(.{ .window_destroyed = win_a }));
    try expectActions(&.{}, m.step(.stop));
    try testing.expect(!m.rendering());
    // And back.
    try expectActions(&.{}, m.step(.start));
    try expectActions(&.{}, m.step(.resumed));
    try expectActions(&.{ .{ .metrics = win_b }, .{ .make_surface = win_b } }, m.step(.{ .window_created = win_b }));
    try testing.expect(m.rendering());
}

test "a resume without a window makes no surface until the window comes" {
    var m: Machine = .{};
    _ = m.step(.attach);
    try expectActions(&.{}, m.step(.start));
    try expectActions(&.{}, m.step(.resumed));
    try testing.expect(!m.rendering());
    try expectActions(&.{ .{ .metrics = win_a }, .{ .make_surface = win_a } }, m.step(.{ .window_created = win_a }));
}

test "a second window before the first is gone takes the surface over, and the first's late destroy changes nothing" {
    var m: Machine = .{};
    _ = m.step(.attach);
    _ = m.step(.{ .window_created = win_a });
    try expectActions(&.{ .{ .drop_surface = win_a }, .{ .metrics = win_b }, .{ .make_surface = win_b } }, m.step(.{ .window_created = win_b }));
    try expectActions(&.{}, m.step(.{ .window_destroyed = win_a }));
    try testing.expectEqual(@as(?Window, win_b), m.surface);
}

test "destroy while rendering drops the surface and asks the app to close, once; nothing renders after" {
    var m: Machine = .{};
    _ = m.step(.attach);
    _ = m.step(.{ .window_created = win_a });
    try expectActions(&.{ .{ .drop_surface = win_a }, .close_request }, m.step(.destroy));
    try expectActions(&.{}, m.step(.{ .window_created = win_b }));
    try expectActions(&.{}, m.step(.destroy));
    try expectActions(&.{}, m.step(.detach));
    try testing.expect(!m.rendering());
}

test "resizes, redraws, focus and the content area become metrics, a frame owed and focus events" {
    var m: Machine = .{};
    try expectActions(&.{}, m.step(.{ .window_resized = win_a })); // no window yet
    _ = m.step(.{ .window_created = win_a });
    try expectActions(&.{.{ .metrics = win_a }}, m.step(.{ .window_resized = win_a }));
    try expectActions(&.{}, m.step(.{ .window_redraw = win_a })); // nothing renders: no loop attached
    _ = m.step(.attach);
    try expectActions(&.{.invalidate}, m.step(.{ .window_redraw = win_a }));
    try expectActions(&.{.{ .focus = true }}, m.step(.{ .focus = true }));
    try expectActions(&.{}, m.step(.{ .focus = true }));
    try expectActions(&.{.{ .metrics = win_a }}, m.step(.content_rect));
    try expectActions(&.{.{ .metrics = win_a }}, m.step(.config_changed));
    try expectActions(&.{}, m.step(.low_memory));
    try testing.expect(m.low_memory);
    try expectActions(&.{.{ .drop_surface = win_a }}, m.step(.detach));
}
