//! Android platform layer (Android targets only): a `std.log` sink that writes to logcat, window references, and the standalone
//! activity (`docs/design/android.md`, "Window, input and lifecycle"): `exportActivity` makes a library the native side of an
//! `android.app.NativeActivity`, whose app runs on a thread of its own against a `HostWindow`, the counterpart of
//! `win32.HostWindow` and `linux.HostWindow`.
//!
//! A library root opts in to the log sink with `pub const std_options: std.Options = .{ .logFn = wgz.android.logFn };`.
//!
//! Threads: the activity's main thread runs the callbacks. It drives the lifecycle machine (`android/lifecycle.zig`), turns what
//! the system says into `input.InputEvent`s on `HostWindow.input`, and makes, starts, stops and drops the frame loop's surface;
//! it never runs app code. The app's `main` runs on a thread wgz starts, and its frame loop on the loop's own render thread.
const std = @import("std");
const builtin = @import("builtin");
const gpu = @import("gpu.zig");
const input = @import("wgz_input");
const surface_mod = @import("surface.zig");
const frame_loop = @import("frame_loop.zig");

/// The pure lifecycle machine both Android shapes drive.
pub const lifecycle = @import("android/lifecycle.zig");
/// Pointer input: `AMotionEvent`s as records, and their translation into wgz pointer events.
pub const motion = @import("android/motion.zig");
/// Key input: `AKeyEvent`s as records, their keys and characters, and their translation into wgz key events.
pub const keys = @import("android/keys.zig");

comptime {
    if (!builtin.target.abi.isAndroid()) @compileError("android is Android-only");
}

const sync = input.sync;
const log = std.log.scoped(.wgz);

extern "log" fn __android_log_write(prio: c_int, tag: [*:0]const u8, text: [*:0]const u8) c_int;

const prio_debug = 3;
const prio_info = 4;
const prio_warn = 5;
const prio_error = 6;

/// Writes one line to logcat under the tag `wgz` (or the log scope's name when it is not `default`).
pub fn logFn(comptime level: std.log.Level, comptime scope: @EnumLiteral(), comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    const text = std.mem.printSentinel(&buf, fmt, args, 0) catch blk: {
        // Truncated: keep what fits, still terminated.
        buf[buf.len - 1] = 0;
        break :blk buf[0 .. buf.len - 1 :0];
    };
    const tag: [:0]const u8 = if (scope == .default) "wgz" else @tagName(scope);
    const prio: c_int = switch (level) {
        .err => prio_error,
        .warn => prio_warn,
        .info => prio_info,
        .debug => prio_debug,
    };
    _ = __android_log_write(prio, tag.ptr, text.ptr);
}

// ---------------------------------------------------------------- the NDK

extern "android" fn ANativeWindow_acquire(window: *anyopaque) void;
extern "android" fn ANativeWindow_release(window: *anyopaque) void;
extern "android" fn ANativeWindow_getWidth(window: *anyopaque) i32;
extern "android" fn ANativeWindow_getHeight(window: *anyopaque) i32;
extern "android" fn ANativeActivity_finish(activity: *Activity) void;
extern "android" fn AConfiguration_new() ?*anyopaque;
extern "android" fn AConfiguration_delete(config: *anyopaque) void;
extern "android" fn AConfiguration_fromAssetManager(out: *anyopaque, am: ?*anyopaque) void;
extern "android" fn AConfiguration_getDensity(config: *anyopaque) i32;
extern "android" fn ALooper_forThread() ?*anyopaque;
extern "android" fn AInputQueue_attachLooper(queue: *anyopaque, looper: ?*anyopaque, ident: c_int, callback: ?*const LooperCallback, data: ?*anyopaque) void;
extern "android" fn AInputQueue_detachLooper(queue: *anyopaque) void;
extern "android" fn AInputQueue_getEvent(queue: *anyopaque, out: *?*anyopaque) i32;
extern "android" fn AInputQueue_preDispatchEvent(queue: *anyopaque, event: *anyopaque) i32;
extern "android" fn AInputQueue_finishEvent(queue: *anyopaque, event: *anyopaque, handled: c_int) void;

extern "android" fn AChoreographer_getInstance() ?*anyopaque;

extern "android" fn AInputEvent_getType(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getAction(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getButtonState(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getEventTime(event: *const anyopaque) i64;
extern "android" fn AMotionEvent_getPointerCount(event: *const anyopaque) usize;
extern "android" fn AMotionEvent_getPointerId(event: *const anyopaque, index: usize) i32;
extern "android" fn AMotionEvent_getToolType(event: *const anyopaque, index: usize) i32;
extern "android" fn AMotionEvent_getX(event: *const anyopaque, index: usize) f32;
extern "android" fn AMotionEvent_getY(event: *const anyopaque, index: usize) f32;
extern "android" fn AMotionEvent_getPressure(event: *const anyopaque, index: usize) f32;
extern "android" fn AMotionEvent_getAxisValue(event: *const anyopaque, axis: i32, index: usize) f32;
extern "android" fn AMotionEvent_getHistorySize(event: *const anyopaque) usize;
extern "android" fn AMotionEvent_getHistoricalEventTime(event: *const anyopaque, history: usize) i64;
extern "android" fn AMotionEvent_getHistoricalX(event: *const anyopaque, index: usize, history: usize) f32;
extern "android" fn AMotionEvent_getHistoricalY(event: *const anyopaque, index: usize, history: usize) f32;
extern "android" fn AMotionEvent_getHistoricalPressure(event: *const anyopaque, index: usize, history: usize) f32;

extern "android" fn AInputEvent_getDeviceId(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getAction(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getKeyCode(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getScanCode(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getMetaState(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getRepeatCount(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getEventTime(event: *const anyopaque) i64;

extern "c" fn __system_property_get(name: [*:0]const u8, value: [*]u8) c_int;

const input_event_key = 1;
const input_event_motion = 2;
const axis_vscroll = 9;
const axis_hscroll = 10;

const LooperCallback = fn (fd: c_int, events: c_int, data: ?*anyopaque) callconv(.c) c_int;
const RefreshCallback = fn (period_ns: i64, data: ?*anyopaque) callconv(.c) void;
/// `AChoreographer_registerRefreshRateCallback` and its unregister twin (API 30, so looked up at run time).
const RefreshRegistrar = fn (choreographer: ?*anyopaque, callback: *const RefreshCallback, data: ?*anyopaque) callconv(.c) void;

/// Takes a reference on an `ANativeWindow*` so it outlives the caller's own (pair with `releaseWindow`).
pub fn acquireWindow(window: *anyopaque) void {
    ANativeWindow_acquire(window);
}

/// Drops a reference taken by `acquireWindow`.
pub fn releaseWindow(window: *anyopaque) void {
    ANativeWindow_release(window);
}

/// `ANativeActivity` (`<android/native_activity.h>`).
pub const Activity = extern struct {
    callbacks: *Callbacks,
    vm: ?*anyopaque,
    env: ?*anyopaque,
    clazz: ?*anyopaque,
    internal_data_path: ?[*:0]const u8,
    external_data_path: ?[*:0]const u8,
    sdk_version: i32,
    instance: ?*anyopaque,
    asset_manager: ?*anyopaque,
    obb_path: ?[*:0]const u8,
};

/// `ARect`.
const ARect = extern struct { left: i32, top: i32, right: i32, bottom: i32 };

/// `ANativeActivityCallbacks`; the framework zeroes them before `ANativeActivity_onCreate`.
pub const Callbacks = extern struct {
    onStart: ?*const fn (*Activity) callconv(.c) void,
    onResume: ?*const fn (*Activity) callconv(.c) void,
    onSaveInstanceState: ?*const fn (*Activity, *usize) callconv(.c) ?*anyopaque,
    onPause: ?*const fn (*Activity) callconv(.c) void,
    onStop: ?*const fn (*Activity) callconv(.c) void,
    onDestroy: ?*const fn (*Activity) callconv(.c) void,
    onWindowFocusChanged: ?*const fn (*Activity, c_int) callconv(.c) void,
    onNativeWindowCreated: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onNativeWindowResized: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onNativeWindowRedrawNeeded: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onNativeWindowDestroyed: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onInputQueueCreated: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onInputQueueDestroyed: ?*const fn (*Activity, *anyopaque) callconv(.c) void,
    onContentRectChanged: ?*const fn (*Activity, *const ARect) callconv(.c) void,
    onConfigurationChanged: ?*const fn (*Activity) callconv(.c) void,
    onLowMemory: ?*const fn (*Activity) callconv(.c) void,
};

/// A JNI `jvalue`.
const JValue = extern union { i: i32, l: ?*anyopaque, j: i64 };

/// The JNI calls `readInsets` and `keyChar` make, by their index in `JNINativeInterface` (`<jni.h>`).
const Jni = struct {
    env: *const *const [232]?*const anyopaque,

    fn call(self: Jni, comptime index: usize, comptime F: type) *const F {
        return @ptrCast(@alignCast(self.env.*[index].?));
    }

    /// Whether the last call threw; the exception is cleared.
    fn threw(self: Jni) bool {
        if (self.call(228, fn (Jni.Env) callconv(.c) u8)(self.env) == 0) return false;
        self.call(17, fn (Jni.Env) callconv(.c) void)(self.env);
        return true;
    }

    const Env = *const *const [232]?*const anyopaque;
    const Obj = ?*anyopaque;

    fn objectMethod(self: Jni, obj: Obj, name: [*:0]const u8, sig: [*:0]const u8, args: []const JValue) ?Obj {
        const cls = self.call(31, fn (Env, Obj) callconv(.c) Obj)(self.env, obj);
        const mid = self.call(33, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, cls, name, sig);
        if (self.threw() or mid == null) return null;
        const r = self.call(36, fn (Env, Obj, Obj, [*]const JValue) callconv(.c) Obj)(self.env, obj, mid, args.ptr);
        if (self.threw()) return null;
        return r;
    }

    fn staticInt(self: Jni, class: [*:0]const u8, name: [*:0]const u8) ?i32 {
        const cls = self.call(6, fn (Env, [*:0]const u8) callconv(.c) Obj)(self.env, class);
        if (self.threw() or cls == null) return null;
        const mid = self.call(113, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, cls, name, "()I");
        if (self.threw() or mid == null) return null;
        const none: [1]JValue = .{.{ .j = 0 }};
        const r = self.call(131, fn (Env, Obj, Obj, [*]const JValue) callconv(.c) i32)(self.env, cls, mid, &none);
        return if (self.threw()) null else r;
    }

    fn intField(self: Jni, obj: Obj, name: [*:0]const u8) ?i32 {
        const cls = self.call(31, fn (Env, Obj) callconv(.c) Obj)(self.env, obj);
        const fid = self.call(94, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, cls, name, "I");
        if (self.threw() or fid == null) return null;
        return self.call(100, fn (Env, Obj, Obj) callconv(.c) i32)(self.env, obj, fid);
    }

    /// `PushLocalFrame`: the local references made until `popFrame` go with it. False when it failed.
    fn pushFrame(self: Jni, capacity: i32) bool {
        const ok = self.call(19, fn (Env, i32) callconv(.c) i32)(self.env, capacity) == 0;
        return !self.threw() and ok;
    }

    fn popFrame(self: Jni) void {
        _ = self.call(20, fn (Env, Obj) callconv(.c) Obj)(self.env, null);
    }

    /// `class.name(args)` for a static method answering an object.
    fn staticObject(self: Jni, class: Obj, name: [*:0]const u8, sig: [*:0]const u8, args: []const JValue) ?Obj {
        const mid = self.call(113, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, class, name, sig);
        if (self.threw() or mid == null) return null;
        const r = self.call(116, fn (Env, Obj, Obj, [*]const JValue) callconv(.c) Obj)(self.env, class, mid, args.ptr);
        return if (self.threw() or r == null) null else r;
    }

    /// `obj.name(args)` for a method answering an `int`.
    fn intMethod(self: Jni, obj: Obj, name: [*:0]const u8, sig: [*:0]const u8, args: []const JValue) ?i32 {
        const cls = self.call(31, fn (Env, Obj) callconv(.c) Obj)(self.env, obj);
        const mid = self.call(33, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, cls, name, sig);
        if (self.threw() or mid == null) return null;
        const r = self.call(51, fn (Env, Obj, Obj, [*]const JValue) callconv(.c) i32)(self.env, obj, mid, args.ptr);
        return if (self.threw()) null else r;
    }
};

/// `KeyEvent.char` for a key event: `KeyCharacterMap.load(device).get(keycode, keys.charMeta(state))` over JNI, asked again without
/// Alt when the layout has nothing for a right Alt (`keys.charMetaNoAlt`). 0 when a call fails. Main thread.
fn keyChar(activity: *Activity, device: i32, keycode: i32, state: u32) u21 {
    const jni: Jni = .{ .env = @ptrCast(@alignCast(activity.env orelse return 0)) };
    if (!jni.pushFrame(4)) return 0;
    defer jni.popFrame();
    const cls = jni.call(6, fn (Jni.Env, [*:0]const u8) callconv(.c) Jni.Obj)(jni.env, "android/view/KeyCharacterMap");
    if (jni.threw() or cls == null) return 0;
    const device_arg: [1]JValue = .{.{ .i = device }};
    const map = jni.staticObject(cls, "load", "(I)Landroid/view/KeyCharacterMap;", &device_arg) orelse return 0;
    const args: [2]JValue = .{ .{ .i = keycode }, .{ .i = @bitCast(keys.charMeta(state)) } };
    var cp = jni.intMethod(map, "get", "(II)I", &args) orelse return 0;
    if (cp == 0 and keys.charMetaNoAlt(state) != keys.charMeta(state)) {
        const plain: [2]JValue = .{ .{ .i = keycode }, .{ .i = @bitCast(keys.charMetaNoAlt(state)) } };
        cp = jni.intMethod(map, "get", "(II)I", &plain) orelse return 0;
    }
    return keys.charOf(cp);
}

/// The system bars' and display cutout's insets over the activity's window (left, top, right, bottom, in pixels), through JNI:
/// `getWindow().getDecorView().getRootWindowInsets().getInsets(WindowInsets.Type.systemBars() | displayCutout())`. Null below
/// API 30, before the view is attached, or when a call fails. Main thread; the local references go when the callback returns.
fn readInsets(activity: *Activity) ?[4]i32 {
    if (activity.sdk_version < 30) return null;
    const jni: Jni = .{ .env = @ptrCast(@alignCast(activity.env orelse return null)) };
    const none: [1]JValue = .{.{ .j = 0 }};
    const window = jni.objectMethod(activity.clazz, "getWindow", "()Landroid/view/Window;", &none) orelse return null;
    const decor = jni.objectMethod(window, "getDecorView", "()Landroid/view/View;", &none) orelse return null;
    const root = jni.objectMethod(decor, "getRootWindowInsets", "()Landroid/view/WindowInsets;", &none) orelse return null;
    if (root == null) return null;
    const bars = jni.staticInt("android/view/WindowInsets$Type", "systemBars") orelse return null;
    const cutout = jni.staticInt("android/view/WindowInsets$Type", "displayCutout") orelse return null;
    const types: [1]JValue = .{.{ .i = bars | cutout }};
    const insets = jni.objectMethod(root, "getInsets", "(I)Landroid/graphics/Insets;", &types) orelse return null;
    if (insets == null) return null;
    return .{
        jni.intField(insets, "left") orelse return null,
        jni.intField(insets, "top") orelse return null,
        jni.intField(insets, "right") orelse return null,
        jni.intField(insets, "bottom") orelse return null,
    };
}

/// The `AMotionEvent` `e` as a record: its pointers (the first `motion.max_pointers`) and its newest `motion.max_history` history
/// samples.
fn readMotion(e: *const anyopaque) motion.Motion {
    const n = @min(AMotionEvent_getPointerCount(e), motion.max_pointers);
    var m: motion.Motion = .{
        .action = @bitCast(AMotionEvent_getAction(e)),
        .buttons = @bitCast(AMotionEvent_getButtonState(e)),
        .time_ns = AMotionEvent_getEventTime(e),
        .pointer_count = @intCast(n),
    };
    for (m.pointers[0..n], 0..) |*p, i| p.* = .{
        .id = @bitCast(AMotionEvent_getPointerId(e, i)),
        .tool = @fromBackingInt(@intCast(@as(u8, @truncate(@as(u32, @bitCast(AMotionEvent_getToolType(e, i))))))),
        .at = .{ .x = AMotionEvent_getX(e, i), .y = AMotionEvent_getY(e, i), .pressure = AMotionEvent_getPressure(e, i) },
        .vscroll = AMotionEvent_getAxisValue(e, axis_vscroll, i),
        .hscroll = AMotionEvent_getAxisValue(e, axis_hscroll, i),
    };
    const samples = AMotionEvent_getHistorySize(e);
    const first = samples -| motion.max_history;
    m.history_count = @intCast(samples - first);
    for (first..samples, 0..) |h, k| {
        m.history_time_ns[k] = AMotionEvent_getHistoricalEventTime(e, h);
        for (m.history[k][0..n], 0..) |*c, i| c.* = .{
            .x = AMotionEvent_getHistoricalX(e, i, h),
            .y = AMotionEvent_getHistoricalY(e, i, h),
            .pressure = AMotionEvent_getHistoricalPressure(e, i, h),
        };
    }
    return m;
}

/// Whether the system property `debug.wgz.record_input` is `1` (`adb shell setprop debug.wgz.record_input 1`, read when the
/// activity starts): then each `AMotionEvent` is logged as its record's bytes in hex (`motion <hex>`, `Motion.encode`), the form
/// `android/motion.zig`'s tests replay (a record longer than about 500 bytes is cut short by the log line's length), and each
/// `AKeyEvent` as its fields (`key action <a> keycode <k> scan <s> meta <m> repeat <r> char <c>`).
fn recordingInput() bool {
    var value: [92]u8 = undefined; // PROP_VALUE_MAX
    const len = __system_property_get("debug.wgz.record_input", &value);
    return len == 1 and value[0] == '1';
}

// ---------------------------------------------------------------- the standalone activity

/// Makes the library the native side of a `NativeActivity` (the manifest `androidApk` writes): exports `ANativeActivity_onCreate`,
/// which makes a `HostWindow` and runs `App.main(host: *HostWindow) !void` on a thread of its own, as `web.exportApp` does for
/// the browser. When `main` returns (or fails, which is logged) the activity finishes. When the system finishes the activity the
/// app gets `close_request` and should return; `onDestroy` waits for it.
pub fn exportActivity(comptime App: type) void {
    const S = struct {
        fn onCreate(activity: *Activity, saved: ?*anyopaque, saved_size: usize) callconv(.c) void {
            _ = saved;
            _ = saved_size;
            HostWindow.start(activity, run) catch |e| {
                log.err("cannot start the app: {t}", .{e});
                ANativeActivity_finish(activity);
            };
        }
        fn run(host: *HostWindow) void {
            App.main(host) catch |e| log.err("the app's main failed: {t}", .{e});
        }
    };
    @export(&S.onCreate, .{ .name = "ANativeActivity_onCreate" });
}

/// What the activity renders with: `HostWindow.attachLoop` makes a surface over each window the activity gets and runs the loop
/// on it with these options.
pub const LoopOptions = struct {
    instance: gpu.Instance,
    adapter: gpu.Adapter,
    device: gpu.Device,
    /// The surface format; null takes the first window's preferred one (`Surface.preferredFormat`), kept for later windows.
    format: ?gpu.TextureFormat = null,
    present_mode: surface_mod.PresentMode = .fifo,
    usage: gpu.TextureUsage = .{ .render_attachment = true },
    on_frame: frame_loop.FrameFn,
    on_tick: ?frame_loop.TickFn = null,
    idle_ms: u32 = 250,
    poll_ns: u64 = 0,
    on_command: ?frame_loop.CommandFn = null,
    userdata: ?*anyopaque = null,
};

/// The activity's window as the app sees it, the counterpart of `linux.HostWindow`: input and metrics from the activity, a wait
/// the activity's events end, and the frame loop on whatever window the activity has (`attachLoop`). Made by `exportActivity`.
pub const HostWindow = struct {
    activity: *Activity,
    /// Events from the activity: `pointer` (`android/motion.zig`), `key` (`android/keys.zig`), `metrics` (0 x 0 while there is no
    /// window, as for an iconified X11 window), `focus` (an `up` for every key still down before a `false`), `close_request`.
    input: input.InputQueue = .{},
    /// Guards the machine, the loop binding and the surface. Taken by the callbacks and by `attachLoop` and `detachLoop`, never by
    /// what the render thread may call.
    lock: sync.Mutex = .{},
    machine: lifecycle.Machine = .{},
    loop: ?*frame_loop.FrameLoop = null,
    loop_opts: ?LoopOptions = null,
    surface: ?surface_mod.Surface = null,
    /// `wait` sleeps on it; every event the app is given and `wake` end the sleep.
    waker: sync.Waker = .{},
    width: std.atomic.Value(u32) = .init(0),
    height: std.atomic.Value(u32) = .init(0),
    scale_bits: std.atomic.Value(u32) = .init(@bitCast(@as(f32, 1))),
    /// The display's refresh interval (`AChoreographer`'s refresh rate callback), 0 until it reports.
    refresh_ns: std.atomic.Value(u32) = .init(0),
    /// `Metrics.safe`, published with the size: its four `f32`s' bits, valid when `has_safe`.
    safe_bits: [4]std.atomic.Value(u32) = @splat(.init(0)),
    has_safe: std.atomic.Value(bool) = .init(false),
    /// The window's system bar and display cutout insets (left, top, right, bottom) as `readInsets` last read them. Main thread.
    insets: ?[4]i32 = null,
    close_requested: std.atomic.Value(bool) = .init(false),
    destroyed: std.atomic.Value(bool) = .init(false),
    /// The thread running the app's `main`.
    thread: ?std.Thread = null,
    input_queue: ?*anyopaque = null,
    /// Pointer state between motion events. Main thread.
    pointers: motion.Translator = .{},
    /// The keys down, released when focus goes. Main thread.
    keyboard: keys.Keyboard = .{},
    /// `recordingInput`, read at start.
    record_input: bool = false,

    const alloc = std.heap.c_allocator;

    fn start(activity: *Activity, comptime run: fn (*HostWindow) void) !void {
        const self = try alloc.create(HostWindow);
        errdefer alloc.destroy(self);
        self.* = .{ .activity = activity, .record_input = recordingInput() };
        self.readScale();
        activity.instance = self;
        const cb = activity.callbacks;
        cb.onStart = onStart;
        cb.onResume = onResume;
        cb.onPause = onPause;
        cb.onStop = onStop;
        cb.onDestroy = onDestroy;
        cb.onWindowFocusChanged = onFocus;
        cb.onNativeWindowCreated = onWindowCreated;
        cb.onNativeWindowResized = onWindowResized;
        cb.onNativeWindowRedrawNeeded = onWindowRedraw;
        cb.onNativeWindowDestroyed = onWindowDestroyed;
        cb.onInputQueueCreated = onInputQueueCreated;
        cb.onInputQueueDestroyed = onInputQueueDestroyed;
        cb.onContentRectChanged = onContentRect;
        cb.onConfigurationChanged = onConfig;
        cb.onLowMemory = onLowMemory;
        refreshRates(self, "AChoreographer_registerRefreshRateCallback");
        const Main = struct {
            fn body(host: *HostWindow) void {
                run(host);
                host.detachLoop();
                // Returning finishes the activity, unless it is finishing already.
                if (!host.destroyed.load(.acquire)) ANativeActivity_finish(host.activity);
            }
        };
        self.thread = try std.Thread.spawn(.{}, Main.body, .{self});
    }

    /// The activity's host; null before `start` set it and after `onDestroy` freed it.
    fn of(activity: *Activity) ?*HostWindow {
        return @ptrCast(@alignCast(activity.instance orelse return null));
    }

    /// Latest metrics (safe from any thread, the render thread included): 0 x 0 while the activity has no window.
    pub fn metrics(self: *const HostWindow) input.Metrics {
        return .{
            .width = self.width.load(.acquire),
            .height = self.height.load(.acquire),
            .scale = @bitCast(self.scale_bits.load(.acquire)),
            .refresh_ns = self.refresh_ns.load(.acquire),
            .safe = if (!self.has_safe.load(.acquire)) null else .{
                .x = @bitCast(self.safe_bits[0].load(.acquire)),
                .y = @bitCast(self.safe_bits[1].load(.acquire)),
                .width = @bitCast(self.safe_bits[2].load(.acquire)),
                .height = @bitCast(self.safe_bits[3].load(.acquire)),
            },
        };
    }

    /// Returns false once the activity is finishing (`close_request` has been given): the app should clean up and return from
    /// `main`. There is nothing to dispatch: the activity's thread delivers everything as it happens.
    pub fn pump(self: *HostWindow) bool {
        return !self.destroyed.load(.acquire);
    }

    /// Reports, once, that the system is finishing the activity (`onDestroy`), and clears it.
    pub fn takeCloseRequest(self: *HostWindow) bool {
        return self.close_requested.swap(false, .acq_rel);
    }

    /// Asks the system to finish the activity (`ANativeActivity_finish`); a `close_request` follows. Safe from any thread.
    pub fn close(self: *HostWindow) void {
        ANativeActivity_finish(self.activity);
    }

    /// Blocks until the activity has given the app an event, `wake` is called, or `timeout_ms` has passed
    /// (`std.math.maxInt(u32)` waits without a limit). It may also return early, so loop on the condition being waited for.
    pub fn wait(self: *HostWindow, timeout_ms: u32) void {
        _ = self.waker.waitNs(if (timeout_ms == std.math.maxInt(u32)) std.math.maxInt(u64) / 2 else @as(u64, timeout_ms) * 1_000_000);
    }

    /// Ends a `wait` (a later one if none is in progress). Safe from any thread.
    pub fn wake(self: *HostWindow) void {
        self.waker.wake();
    }

    /// Text input and the soft keyboard come with W5; until then this does nothing.
    pub fn setTextInput(self: *HostWindow, enabled: bool, caret: input.Rect) void {
        _ = self;
        _ = enabled;
        _ = caret;
    }

    /// Renders through `loop` from now on: a surface over each window the activity gets, the loop started on it with `opts` and the
    /// window's metrics, and the loop stopped and the surface dropped when the window goes, inside the system's callback. The
    /// device and everything on it are the app's and stay. `loop` must stay where it is until `detachLoop` (or `main` returns).
    /// App thread; never from the render thread.
    pub fn attachLoop(self: *HostWindow, loop: *frame_loop.FrameLoop, opts: LoopOptions) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.loop = loop;
        self.loop_opts = opts;
        self.apply(self.machine.step(.attach));
    }

    /// Stops the loop and drops its surface; the loop is the app's again. App thread; never from the render thread.
    pub fn detachLoop(self: *HostWindow) void {
        self.lock.lock();
        defer self.lock.unlock();
        if (self.loop == null) return;
        self.apply(self.machine.step(.detach));
        self.loop = null;
        self.loop_opts = null;
    }

    /// The surface format the loop renders in: the one `attachLoop` was given or the first window took; null before then.
    pub fn format(self: *HostWindow) ?gpu.TextureFormat {
        self.lock.lock();
        defer self.lock.unlock();
        return if (self.loop_opts) |o| o.format else null;
    }

    // ------------------------------------------------ callbacks (the activity's main thread)

    fn deliver(activity: *Activity, cb: lifecycle.Callback) void {
        const self = of(activity) orelse return;
        self.lock.lock();
        defer self.lock.unlock();
        self.apply(self.machine.step(cb));
    }

    /// Performs the machine's actions, in order. The lock is held.
    fn apply(self: *HostWindow, actions: lifecycle.Actions) void {
        for (actions.slice()) |a| switch (a) {
            .drop_surface => |w| {
                self.dropSurface();
                ANativeWindow_release(w);
            },
            .make_surface => |w| {
                ANativeWindow_acquire(w);
                self.makeSurface(w);
            },
            .metrics => |w| self.publish(@intCast(@max(0, ANativeWindow_getWidth(w))), @intCast(@max(0, ANativeWindow_getHeight(w)))),
            .metrics_gone => self.publish(0, 0),
            .invalidate => if (self.loop) |l| l.invalidate(),
            .focus => |f| {
                if (!f) self.keyboard.releaseAll(Sink{ .host = self });
                self.push(.{ .focus = f });
            },
            .close_request => {
                self.close_requested.store(true, .release);
                self.destroyed.store(true, .release);
                self.push(.close_request);
            },
        };
    }

    fn push(self: *HostWindow, ev: input.InputEvent) void {
        _ = self.input.push(ev);
        self.waker.wake();
    }

    /// Where the translators deliver: the host's `push`.
    const Sink = struct {
        host: *HostWindow,

        pub fn push(s: Sink, ev: input.InputEvent) void {
            s.host.push(ev);
        }
    };

    fn publish(self: *HostWindow, w: u32, h: u32) void {
        self.width.store(w, .release);
        self.height.store(h, .release);
        if (self.insets) |in| {
            const r = lifecycle.safeRect(in, w, h);
            for ([_]f32{ r.x, r.y, r.width, r.height }, &self.safe_bits) |v, *bits| bits.store(@bitCast(v), .release);
        }
        self.has_safe.store(self.insets != null, .release);
        const m = self.metrics();
        if (self.surface != null) if (self.loop) |l| l.resize(m);
        self.push(.{ .metrics = m });
    }

    fn makeSurface(self: *HostWindow, w: *anyopaque) void {
        const loop = self.loop.?;
        const o = &self.loop_opts.?;
        const surf = surface_mod.Surface.fromAndroidNativeWindow(o.instance, w) catch |e| {
            log.err("no surface over the window: {t}", .{e});
            return;
        };
        const fmt = o.format orelse surf.preferredFormat(o.adapter) orelse {
            log.err("the window's surface offers no format", .{});
            surf.deinit();
            return;
        };
        o.format = fmt;
        self.surface = surf;
        loop.init(.{
            .surface = surf,
            .device = o.device,
            .format = fmt,
            .metrics = self.metrics(),
            .present_mode = o.present_mode,
            .usage = o.usage,
            .on_frame = o.on_frame,
            .on_tick = o.on_tick,
            .idle_ms = o.idle_ms,
            .poll_ns = o.poll_ns,
            .on_command = o.on_command,
            .userdata = o.userdata,
            .input = &self.input,
        });
        loop.start() catch |e| log.err("cannot start the frame loop: {t}", .{e});
    }

    fn dropSurface(self: *HostWindow) void {
        const surf = self.surface orelse return;
        if (self.loop) |l| l.stop();
        surf.deinit();
        self.surface = null;
    }

    /// Registers (or unregisters) `onRefresh` with the main thread's choreographer through `name`, where the system has it (API
    /// 30 and later; below, `refresh_ns` stays 0, unknown). Main thread.
    fn refreshRates(self: *HostWindow, comptime name: [:0]const u8) void {
        const lib = std.c.dlopen("libandroid.so", .{ .NOW = true }) orelse return;
        const f: *const RefreshRegistrar = @ptrCast(@alignCast(std.c.dlsym(lib, name) orelse return));
        f(AChoreographer_getInstance(), onRefresh, self);
    }

    /// The display's refresh interval changed (and once on registration): publish it with the metrics. Main thread.
    fn onRefresh(period_ns: i64, data: ?*anyopaque) callconv(.c) void {
        const self: *HostWindow = @ptrCast(@alignCast(data.?));
        self.refresh_ns.store(@intCast(std.math.clamp(period_ns, 0, std.math.maxInt(u32))), .release);
        deliver(self.activity, .config_changed);
    }

    /// Reads the window's insets again, keeping the last ones while the view has none to give (not attached yet). Main thread.
    fn refreshInsets(self: *HostWindow) void {
        if (readInsets(self.activity)) |in| self.insets = in;
    }

    /// The density from the configuration: `scale` is dpi / 160, Android's baseline.
    fn readScale(self: *HostWindow) void {
        const config = AConfiguration_new() orelse return;
        defer AConfiguration_delete(config);
        AConfiguration_fromAssetManager(config, self.activity.asset_manager);
        const dpi = AConfiguration_getDensity(config);
        if (dpi > 0) self.scale_bits.store(@bitCast(@as(f32, @floatFromInt(dpi)) / 160), .release);
    }

    fn onStart(a: *Activity) callconv(.c) void {
        deliver(a, .start);
    }
    fn onResume(a: *Activity) callconv(.c) void {
        deliver(a, .resumed);
    }
    fn onPause(a: *Activity) callconv(.c) void {
        deliver(a, .paused);
    }
    fn onStop(a: *Activity) callconv(.c) void {
        deliver(a, .stop);
    }
    fn onFocus(a: *Activity, focused: c_int) callconv(.c) void {
        deliver(a, .{ .focus = focused != 0 });
    }
    fn onWindowCreated(a: *Activity, w: *anyopaque) callconv(.c) void {
        if (of(a)) |self| self.refreshInsets();
        deliver(a, .{ .window_created = w });
    }
    fn onWindowResized(a: *Activity, w: *anyopaque) callconv(.c) void {
        if (of(a)) |self| self.refreshInsets();
        deliver(a, .{ .window_resized = w });
    }
    fn onWindowRedraw(a: *Activity, w: *anyopaque) callconv(.c) void {
        deliver(a, .{ .window_redraw = w });
    }
    fn onWindowDestroyed(a: *Activity, w: *anyopaque) callconv(.c) void {
        deliver(a, .{ .window_destroyed = w });
    }
    /// The layout changed, and with it maybe the system bars and cutouts over the window.
    fn onContentRect(a: *Activity, _: *const ARect) callconv(.c) void {
        if (of(a)) |self| self.refreshInsets();
        deliver(a, .content_rect);
    }
    fn onConfig(a: *Activity) callconv(.c) void {
        if (of(a)) |self| {
            self.readScale();
            self.refreshInsets();
        }
        deliver(a, .config_changed);
    }
    fn onLowMemory(a: *Activity) callconv(.c) void {
        deliver(a, .low_memory);
    }

    /// The activity is finishing: the surface is dropped and the app asked to close; this waits for its `main` to return, then
    /// frees the host.
    fn onDestroy(a: *Activity) callconv(.c) void {
        const self = of(a) orelse return;
        deliver(a, .destroy);
        refreshRates(self, "AChoreographer_unregisterRefreshRateCallback");
        if (self.thread) |t| t.join();
        a.instance = null;
        alloc.destroy(self);
    }

    /// Input is read on the main thread's looper (`onInput`).
    fn onInputQueueCreated(a: *Activity, queue: *anyopaque) callconv(.c) void {
        const self = of(a) orelse return;
        self.input_queue = queue;
        AInputQueue_attachLooper(queue, ALooper_forThread(), 1, onInput, self);
    }
    fn onInputQueueDestroyed(a: *Activity, queue: *anyopaque) callconv(.c) void {
        AInputQueue_detachLooper(queue);
        if (of(a)) |self| self.input_queue = null;
    }
    /// Reads every event waiting and translates it onto `input`: a motion event is reported handled, a key event when it is a key
    /// wgz names (the others, volume and media keys, go back to the system). The batch ends with `Translator.flush`.
    fn onInput(_: c_int, _: c_int, data: ?*anyopaque) callconv(.c) c_int {
        const self: *HostWindow = @ptrCast(@alignCast(data.?));
        const queue = self.input_queue orelse return 0;
        var ev: ?*anyopaque = null;
        while (AInputQueue_getEvent(queue, &ev) >= 0) {
            const e = ev orelse continue;
            if (AInputQueue_preDispatchEvent(queue, e) != 0) continue;
            var handled: c_int = 0;
            if (AInputEvent_getType(e) == input_event_motion) {
                const m = readMotion(e);
                if (self.record_input) {
                    var buf: [motion.Motion.max_bytes]u8 = undefined;
                    log.info("motion {x}", .{m.encode(&buf)});
                }
                self.pointers.translate(&m, Sink{ .host = self });
                handled = 1;
            } else if (AInputEvent_getType(e) == input_event_key) {
                const state: u32 = @bitCast(AKeyEvent_getMetaState(e));
                const r: keys.KeyRecord = .{
                    .action = @bitCast(AKeyEvent_getAction(e)),
                    .keycode = @bitCast(AKeyEvent_getKeyCode(e)),
                    .scancode = @bitCast(AKeyEvent_getScanCode(e)),
                    .meta = state,
                    .repeat = @bitCast(AKeyEvent_getRepeatCount(e)),
                    .time_ns = AKeyEvent_getEventTime(e),
                    .char = keyChar(self.activity, AInputEvent_getDeviceId(e), AKeyEvent_getKeyCode(e), state),
                };
                if (self.record_input) log.info("key action {d} keycode {d} scan {d} meta 0x{x} repeat {d} char {d}", .{ r.action, r.keycode, r.scancode, r.meta, r.repeat, r.char });
                handled = @intFromBool(self.keyboard.translate(r, Sink{ .host = self }));
            }
            AInputQueue_finishEvent(queue, e, handled);
        }
        self.pointers.flush(Sink{ .host = self });
        return 1;
    }
};
