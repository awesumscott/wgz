//! Android platform layer (Android targets only): a `std.log` sink that writes to logcat, window references, and the standalone
//! activity (`docs/design/android.md`, "Window, input and lifecycle"): `exportActivity` makes a library the native side of an
//! `android.app.NativeActivity`, whose app runs on a thread of its own against a `HostWindow`, the counterpart of
//! `win32.HostWindow` and `linux.HostWindow`; and the embedded shape, `ChildSurface`, the frame loop over a window a managed host
//! owns. Both drive one lifecycle machine through a `Presenter`.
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
/// Text input: what the IME does to the Java view's connection, as `text` and `preedit` events.
pub const text = @import("android/text.zig");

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
    const line = std.mem.printSentinel(&buf, fmt, args, 0) catch blk: {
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
    _ = __android_log_write(prio, tag.ptr, line.ptr);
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
extern "android" fn ALooper_addFd(looper: ?*anyopaque, fd: c_int, ident: c_int, events: c_int, callback: ?*const LooperCallback, data: ?*anyopaque) c_int;
extern "android" fn ALooper_removeFd(looper: ?*anyopaque, fd: c_int) c_int;
extern "android" fn AInputQueue_attachLooper(queue: *anyopaque, looper: ?*anyopaque, ident: c_int, callback: ?*const LooperCallback, data: ?*anyopaque) void;
extern "android" fn AInputQueue_detachLooper(queue: *anyopaque) void;
extern "android" fn AInputQueue_getEvent(queue: *anyopaque, out: *?*anyopaque) i32;
extern "android" fn AInputQueue_preDispatchEvent(queue: *anyopaque, event: *anyopaque) i32;
extern "android" fn AInputQueue_finishEvent(queue: *anyopaque, event: *anyopaque, handled: c_int) void;

extern "android" fn AChoreographer_getInstance() ?*anyopaque;

extern "android" fn AInputEvent_getType(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getAction(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getButtonState(event: *const anyopaque) i32;
extern "android" fn AMotionEvent_getFlags(event: *const anyopaque) i32;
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
extern "android" fn AKeyEvent_getFlags(event: *const anyopaque) i32;
extern "android" fn AKeyEvent_getEventTime(event: *const anyopaque) i64;

extern "c" fn __system_property_get(name: [*:0]const u8, value: [*]u8) c_int;

const input_event_key = 1;
const input_event_motion = 2;
const axis_vscroll = 9;
const axis_hscroll = 10;
const looper_poll_callback = -2;
const looper_event_input = 1;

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
const JValue = extern union { z: u8, i: i32, f: f32, l: ?*anyopaque, j: i64 };

/// A JNI `JNINativeMethod`, for `RegisterNatives`.
const NativeMethod = extern struct { name: [*:0]const u8, signature: [*:0]const u8, fn_ptr: *const anyopaque };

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

    /// `obj.name(args)` for a method answering nothing; false when it could not be called or threw.
    fn voidMethod(self: Jni, obj: Obj, name: [*:0]const u8, sig: [*:0]const u8, args: []const JValue) bool {
        const cls = self.call(31, fn (Env, Obj) callconv(.c) Obj)(self.env, obj);
        const mid = self.call(33, fn (Env, Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Obj)(self.env, cls, name, sig);
        if (self.threw() or mid == null) return false;
        self.call(63, fn (Env, Obj, Obj, [*]const JValue) callconv(.c) void)(self.env, obj, mid, args.ptr);
        return !self.threw();
    }

    /// A Java string's UTF-16 units, in `buf` when they fit, else in memory from `alloc` (the caller frees what is not `buf`);
    /// null when that fails.
    fn stringUnits(self: Jni, str: Obj, buf: []u16, alloc: std.mem.Allocator) ?[]u16 {
        if (str == null) return buf[0..0];
        const len: usize = @intCast(@max(0, self.call(164, fn (Env, Obj) callconv(.c) i32)(self.env, str)));
        const out = if (len <= buf.len) buf[0..len] else alloc.alloc(u16, len) catch return null;
        self.call(220, fn (Env, Obj, i32, i32, [*]u16) callconv(.c) void)(self.env, str, 0, @intCast(len), out.ptr);
        return out;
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
        .flags = @bitCast(AMotionEvent_getFlags(e)),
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
/// `AKeyEvent` as its fields (`key action <a> keycode <k> scan <s> meta <m> repeat <r> flags <f> char <c>`).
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

/// What the app renders with: `HostWindow.withLoop` and `ChildSurface.attachLoop` make a surface over each window and run the
/// loop on it with these options.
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

/// What both shapes share: the lifecycle machine, the app's frame loop and the surface over the window, and the window's metrics.
/// `step` takes each callback and performs the surface's actions inside it, so a window the system destroys has nothing rendering
/// to it when the callback returns.
const Presenter = struct {
    /// Guards the machine, the loop binding, the surface and `insets`. Taken by the callbacks and by `attachLoop` and
    /// `detachLoop`, never by what the render thread may call.
    lock: sync.Mutex = .{},
    machine: lifecycle.Machine = .{},
    loop: ?*frame_loop.FrameLoop = null,
    loop_opts: ?LoopOptions = null,
    /// The surface format the loop renders in (`LoopOptions.format`, or the first window's), as `gpu.TextureFormat`'s value; 0 while
    /// none. Atomic, so `format` takes no lock: the callbacks hold `lock` while they join the render thread.
    format_word: std.atomic.Value(u32) = .init(0),
    surface: ?surface_mod.Surface = null,
    width: std.atomic.Value(u32) = .init(0),
    height: std.atomic.Value(u32) = .init(0),
    scale_bits: std.atomic.Value(u32) = .init(@bitCast(@as(f32, 1))),
    /// The display's refresh interval, 0 while unknown.
    refresh_ns: std.atomic.Value(u32) = .init(0),
    /// `Metrics.safe`, published with the size: its four `f32`s' bits, valid when `has_safe`.
    safe_bits: [4]std.atomic.Value(u32) = @splat(.init(0)),
    has_safe: std.atomic.Value(bool) = .init(false),
    /// The window's system bar and display cutout insets (left, top, right, bottom), null while unknown.
    insets: ?[4]i32 = null,
    /// Where each `metrics` event goes, also the loop's input queue; none when null.
    events: ?*input.InputQueue = null,
    /// Woken with each `metrics` event.
    waker: ?*sync.Waker = null,

    /// What a step leaves to the owner, in this order after the surface's actions.
    const Rest = struct { focus: ?bool = null, close_request: bool = false };

    fn metrics(self: *const Presenter) input.Metrics {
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

    /// A loop and its options, as `attachLoop` binds them.
    const Binding = struct { loop: *frame_loop.FrameLoop, opts: LoopOptions };

    /// Renders through `loop` from now on. A loop already attached is detached first (stopped, its surface dropped), so only one
    /// renders into the window; answers it, for `restore`.
    fn attachLoop(self: *Presenter, loop: *frame_loop.FrameLoop, opts: LoopOptions) ?Binding {
        self.lock.lock();
        defer self.lock.unlock();
        const was: ?Binding = if (self.loop) |l| .{ .loop = l, .opts = self.loop_opts.? } else null;
        self.detachLocked();
        self.loop = loop;
        self.loop_opts = opts;
        self.publishFormat();
        _ = self.apply(self.machine.step(.attach));
        return was;
    }

    /// Detaches the loop attached, then attaches `was` again, if any (what `attachLoop` answered).
    fn restore(self: *Presenter, was: ?Binding) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.detachLocked();
        const b = was orelse return;
        self.loop = b.loop;
        self.loop_opts = b.opts;
        self.publishFormat();
        _ = self.apply(self.machine.step(.attach));
    }

    fn detachLoop(self: *Presenter) void {
        self.lock.lock();
        defer self.lock.unlock();
        self.detachLocked();
    }

    fn detachLocked(self: *Presenter) void {
        if (self.loop == null) return;
        _ = self.apply(self.machine.step(.detach));
        self.loop = null;
        self.loop_opts = null;
        self.publishFormat();
    }

    fn format(self: *const Presenter) ?gpu.TextureFormat {
        const w = self.format_word.load(.acquire);
        return if (w == 0) null else @fromBackingInt(@intCast(w));
    }

    /// Publishes the loop's format for `format`. The lock is held.
    fn publishFormat(self: *Presenter) void {
        const f = if (self.loop_opts) |o| o.format else null;
        self.format_word.store(if (f) |x| @backingInt(x) else 0, .release);
    }

    /// Steps the machine with `cb` and performs the surface's actions, under the lock; answers the rest.
    fn step(self: *Presenter, cb: lifecycle.Callback) Rest {
        self.lock.lock();
        defer self.lock.unlock();
        return self.apply(self.machine.step(cb));
    }

    /// Performs the machine's actions, in order, and answers those that are the owner's. The lock is held.
    fn apply(self: *Presenter, actions: lifecycle.Actions) Rest {
        var rest: Rest = .{};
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
            .focus => |f| rest.focus = f,
            .close_request => rest.close_request = true,
        };
        return rest;
    }

    fn publish(self: *Presenter, w: u32, h: u32) void {
        self.width.store(w, .release);
        self.height.store(h, .release);
        if (self.insets) |in| {
            const r = lifecycle.safeRect(in, w, h);
            for ([_]f32{ r.x, r.y, r.width, r.height }, &self.safe_bits) |v, *bits| bits.store(@bitCast(v), .release);
        }
        self.has_safe.store(self.insets != null, .release);
        const m = self.metrics();
        if (self.surface != null) if (self.loop) |l| l.resize(m);
        if (self.events) |q| _ = q.push(.{ .metrics = m });
        if (self.waker) |wk| wk.wake();
    }

    fn makeSurface(self: *Presenter, w: *anyopaque) void {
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
        self.publishFormat();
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
            .input = self.events,
        });
        loop.start() catch |e| log.err("cannot start the frame loop: {t}", .{e});
    }

    /// Stops the loop and drops the surface. `deinit` also detaches the loop from `events`, so once the window, a detach or a
    /// destroy has taken the surface, pushes to the queue no longer touch the loop and the app may free it; the next surface's
    /// `init` attaches it again.
    fn dropSurface(self: *Presenter) void {
        const surf = self.surface orelse return;
        if (self.loop) |l| l.deinit();
        surf.deinit();
        self.surface = null;
    }
};

/// The embedded shape (`docs/design/android.md`, "Window, input and lifecycle"): the app's frame loop over a window a managed
/// host owns (a `SurfaceView`'s `ANativeWindow*`), the counterpart of `win32.ChildWindow` for a host that keeps its activity, views
/// and input. The host calls `windowCreated`, `windowChanged`, `windowRedrawNeeded` and `windowDestroyed` from its
/// `SurfaceHolder.Callback`s, on the same lifecycle machine the standalone activity drives: the loop renders exactly while one is
/// attached and the host has a window it has not destroyed, and `windowDestroyed` returns only once nothing renders to the window
/// (the loop stopped and the surface dropped); the device and everything on it stay, and the next window gets a new surface. The
/// window is the host's: wgz holds a reference on it only while its surface exists.
///
/// Threads: the `window*` calls, `setScale`, `attachLoop`, `detachLoop` and `deinit` may come from any thread but the render
/// thread, one at a time or not (they take a lock); `metrics` from any.
pub const ChildSurface = struct {
    present: Presenter = .{},

    /// What `init` takes.
    pub const Options = struct {
        /// `Metrics.scale`: the display's density / 160.
        scale: f32 = 1,
        /// Where `metrics` events go (each window's size, and 0 x 0 when it is destroyed), also the frame loop's input queue;
        /// none when null.
        input: ?*input.InputQueue = null,
    };

    /// A child surface with no window and no loop yet.
    pub fn init(opts: Options) ChildSurface {
        var self: ChildSurface = .{};
        self.present.scale_bits.store(@bitCast(opts.scale), .release);
        self.present.events = opts.input;
        return self;
    }

    /// Stops the loop and drops the surface, if any; nothing renders afterwards and later calls do nothing. The loop is the
    /// app's again.
    pub fn deinit(self: *ChildSurface) void {
        _ = self.present.step(.destroy);
    }

    /// The host has a window (`surfaceCreated`): its metrics are published, and the loop, if attached, renders into it. A window
    /// that arrives before the last is destroyed takes over at once.
    pub fn windowCreated(self: *ChildSurface, window: *anyopaque) void {
        _ = self.present.step(.{ .window_created = window });
    }

    /// The window's size or format changed (`surfaceChanged`): its metrics are published and the loop follows.
    pub fn windowChanged(self: *ChildSurface, window: *anyopaque) void {
        _ = self.present.step(.{ .window_resized = window });
    }

    /// The system wants the window redrawn (`surfaceRedrawNeeded`): the loop owes a frame.
    pub fn windowRedrawNeeded(self: *ChildSurface, window: *anyopaque) void {
        _ = self.present.step(.{ .window_redraw = window });
    }

    /// The window is going (`surfaceDestroyed`): when this returns nothing renders to it and wgz holds no reference on it.
    /// Metrics of 0 x 0 are published. A window that is not the current one changes nothing.
    pub fn windowDestroyed(self: *ChildSurface, window: *anyopaque) void {
        _ = self.present.step(.{ .window_destroyed = window });
    }

    /// The display's density changed: `Metrics.scale` is `scale` from now on, published with the window's size.
    pub fn setScale(self: *ChildSurface, scale: f32) void {
        self.present.scale_bits.store(@bitCast(scale), .release);
        _ = self.present.step(.config_changed);
    }

    /// Renders through `loop` from now on: a surface over each window the host gives, the loop started on it with `opts` and the
    /// window's metrics. A loop already attached is detached first (stopped, its surface dropped). `loop` must stay where it is
    /// until it is detached: by `detachLoop`, another `attachLoop` or `deinit`.
    pub fn attachLoop(self: *ChildSurface, loop: *frame_loop.FrameLoop, opts: LoopOptions) void {
        _ = self.present.attachLoop(loop, opts);
    }

    /// Stops the loop and drops its surface; the loop is the app's again.
    pub fn detachLoop(self: *ChildSurface) void {
        self.present.detachLoop();
    }

    /// The surface format the loop renders in: the one `attachLoop` was given or the first window took; null before then and
    /// once the loop is detached. Safe from any thread, the render thread included.
    pub fn format(self: *const ChildSurface) ?gpu.TextureFormat {
        return self.present.format();
    }

    /// Latest metrics (safe from any thread): the window's size and the scale, 0 x 0 while there is no window.
    pub fn metrics(self: *const ChildSurface) input.Metrics {
        return self.present.metrics();
    }
};

/// The activity's window as the app sees it, the counterpart of `linux.HostWindow`: input and metrics from the activity, a wait
/// the activity's events end, and the frame loop on whatever window the activity has (`withLoop`). Made by `exportActivity`.
pub const HostWindow = struct {
    activity: *Activity,
    /// Events from the activity: `pointer` (`android/motion.zig`), `key` (`android/keys.zig`), `metrics` (0 x 0 while there is no
    /// window, as for an iconified X11 window), `focus` (an `up` for every key still down before a `false`), `close_request`.
    input: input.InputQueue = .{},
    /// The lifecycle machine, the loop and the surface over the activity's window, and the metrics (the refresh interval from
    /// `AChoreographer`'s refresh rate callback, the insets as `readInsets` last read them).
    present: Presenter = .{},
    /// `wait` sleeps on it; every event the app is given and `wake` end the sleep.
    waker: sync.Waker = .{},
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
    /// Text input and the composition. Main thread.
    text: text.Text = .{},
    /// The Java view (`dev.wgz.TextInput`, a global reference), made at the first `setTextInput(true)`. Main thread.
    view: ?*anyopaque = null,
    /// The view was tried for and could not be made (an APK built without `text_input`): text input stays off. Main thread.
    no_view: bool = false,
    /// What `setTextInput` last asked, and a count of its calls; under `request_lock`, from any thread.
    request_lock: sync.Mutex = .{},
    want_text: bool = false,
    want_caret: input.Rect = .{},
    want_gen: u32 = 0,
    /// The `want_gen` the main thread last applied.
    applied_gen: u32 = 0,
    /// Counts `cancelComposition` calls (any thread); the main thread cancels when it sees it move.
    cancel_gen: std.atomic.Value(u32) = .init(0),
    applied_cancel: u32 = 0,
    /// An eventfd on the main thread's looper: `setTextInput` and `cancelComposition` write it, `onRequest` applies them.
    request_fd: c_int = -1,

    const alloc = std.heap.c_allocator;

    /// Makes the host, registers it with the activity (the instance, the callbacks, the request fd on the main thread's looper,
    /// the refresh rate callback) and starts `run` on a thread of its own. On failure nothing stays registered and the host is
    /// freed, so the activity's callbacks find none.
    fn start(activity: *Activity, comptime run: fn (*HostWindow) void) !void {
        const self = try alloc.create(HostWindow);
        errdefer alloc.destroy(self);
        self.* = .{ .activity = activity, .record_input = recordingInput() };
        self.present.events = &self.input;
        self.present.waker = &self.waker;
        self.readScale();
        self.request_fd = std.c.eventfd(0, 0o4000 | 0o2000000); // EFD_NONBLOCK | EFD_CLOEXEC
        if (self.request_fd < 0) return error.SystemResources;
        errdefer _ = std.c.close(self.request_fd);
        if (ALooper_addFd(ALooper_forThread(), self.request_fd, looper_poll_callback, looper_event_input, onRequest, self) != 1) return error.SystemResources;
        errdefer _ = ALooper_removeFd(ALooper_forThread(), self.request_fd);
        activity.instance = self;
        errdefer activity.instance = null;
        const cb = activity.callbacks;
        const before = cb.*;
        errdefer cb.* = before;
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
        errdefer refreshRates(self, "AChoreographer_unregisterRefreshRateCallback");
        const Main = struct {
            fn body(host: *HostWindow) void {
                run(host); // `withLoop` has detached any loop: nothing of `main`'s frame is used after it returns
                // Returning finishes the activity, unless it is finishing already.
                if (!host.destroyed.load(.acquire)) ANativeActivity_finish(host.activity);
            }
        };
        self.thread = try gpu.fault.spawn(.{}, Main.body, .{self});
    }

    /// The activity's host; null before `start` set it and after `onDestroy` freed it.
    fn of(activity: *Activity) ?*HostWindow {
        return @ptrCast(@alignCast(activity.instance orelse return null));
    }

    /// Latest metrics (safe from any thread, the render thread included): 0 x 0 while the activity has no window.
    pub fn metrics(self: *const HostWindow) input.Metrics {
        return self.present.metrics();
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

    /// Turns text input on or off, with the caret in physical pixels from the window's origin (the IME is told where it is, for
    /// a candidate window it places there). On shows the soft keyboard and connects the IME to wgz's view: committed text arrives
    /// as `text` (a hardware key's character too), the composition as `preedit` (Android has no system-drawn composition, so
    /// the app always gets it). Off ends a composition uncommitted (an empty `preedit` if one shows) and hides the keyboard.
    /// Focus loss commits the composition: the empty `preedit`, its text as `text`, then the key releases and `focus == false`.
    /// Needs an APK built with `text_input` (`androidApk`), else it does nothing but log once. Safe from any thread; the
    /// activity's thread applies it, so an off then on before it does may be one change (use `cancelComposition` to end a
    /// composition).
    pub fn setTextInput(self: *HostWindow, enabled: bool, caret: input.Rect) void {
        self.request_lock.lock();
        self.want_text = enabled;
        self.want_caret = caret;
        self.want_gen +%= 1;
        self.request_lock.unlock();
        self.poke();
    }

    /// Ends the IME's composition without committing it: one empty `preedit` if one shows, no `text` from it, and the IME starts
    /// over; text input stays on and the caret where it was. For an app whose own focus moves to another field. Safe from any
    /// thread; calls are counted, never merged with `setTextInput`, and the activity's thread applies them before it. Nothing
    /// with text input off.
    pub fn cancelComposition(self: *HostWindow) void {
        _ = self.cancel_gen.fetchAdd(1, .acq_rel);
        self.poke();
    }

    fn poke(self: *HostWindow) void {
        const one: u64 = 1;
        _ = std.c.write(self.request_fd, std.mem.asBytes(&one), 8);
    }

    /// Renders through `loop` while `body(args...)` runs on the calling thread, and returns what it returns: a surface over each
    /// window the activity gets, the loop started on it with `opts` and the window's metrics, and the loop stopped and the surface
    /// dropped when the window goes, inside the system's callback. Before `withLoop` returns, however `body` ends, the loop is
    /// stopped, its surface dropped and detached from the host, so the loop, the device and what `opts` names may live in the
    /// caller's frame: `main` cannot leave a loop rendering after it returns. Inside `body`, another `withLoop` renders through
    /// its own loop and attaches this one again when it returns. App thread; never from the render thread.
    pub fn withLoop(self: *HostWindow, loop: *frame_loop.FrameLoop, opts: LoopOptions, comptime body: anytype, args: anytype) @typeInfo(@TypeOf(body)).@"fn".return_type.? {
        const was = self.present.attachLoop(loop, opts);
        defer self.present.restore(was);
        return @call(.auto, body, args);
    }

    /// The surface format the loop renders in: the one `withLoop` was given or the first window took; null before then and
    /// outside `withLoop`. Safe from any thread, the render thread included.
    pub fn format(self: *const HostWindow) ?gpu.TextureFormat {
        return self.present.format();
    }

    // ------------------------------------------------ callbacks (the activity's main thread)

    /// Steps the machine with `cb`: the presenter performs the surface's actions, then the host the focus and close ones.
    fn deliver(activity: *Activity, cb: lifecycle.Callback) void {
        const self = of(activity) orelse return;
        const rest = self.present.step(cb);
        if (rest.focus) |f| {
            if (!f) {
                if (self.text.focusLost(Sink{ .host = self })) self.restartIme();
                self.keyboard.releaseAll(Sink{ .host = self });
            }
            self.push(.{ .focus = f });
        }
        if (rest.close_request) {
            self.close_requested.store(true, .release);
            self.destroyed.store(true, .release);
            self.push(.close_request);
        }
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
        self.present.refresh_ns.store(@intCast(std.math.clamp(period_ns, 0, std.math.maxInt(u32))), .release);
        deliver(self.activity, .config_changed);
    }

    /// Reads the window's insets again, keeping the last ones while the view has none to give (not attached yet). Main thread.
    fn refreshInsets(self: *HostWindow) void {
        const in = readInsets(self.activity) orelse return;
        self.present.lock.lock();
        defer self.present.lock.unlock();
        self.present.insets = in;
    }

    /// The density from the configuration: `scale` is dpi / 160, Android's baseline.
    fn readScale(self: *HostWindow) void {
        if (self.activity.asset_manager == null) return;
        const config = AConfiguration_new() orelse return;
        defer AConfiguration_delete(config);
        AConfiguration_fromAssetManager(config, self.activity.asset_manager);
        const dpi = AConfiguration_getDensity(config);
        if (dpi > 0) self.present.scale_bits.store(@bitCast(@as(f32, @floatFromInt(dpi)) / 160), .release);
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
        _ = ALooper_removeFd(ALooper_forThread(), self.request_fd);
        _ = std.c.close(self.request_fd);
        if (self.view) |v| {
            const j = self.jni();
            _ = j.voidMethod(v, "detach", "()V", &.{});
            j.call(22, fn (Jni.Env, Jni.Obj) callconv(.c) void)(j.env, v);
        }
        a.instance = null;
        alloc.destroy(self);
    }

    // ------------------------------------------------ text input (the activity's main thread)

    fn jni(self: *HostWindow) Jni {
        return .{ .env = @ptrCast(@alignCast(self.activity.env.?)) };
    }

    /// `setTextInput` or `cancelComposition` was called: applies what changed, the cancels first.
    fn onRequest(fd: c_int, _: c_int, data: ?*anyopaque) callconv(.c) c_int {
        const self: *HostWindow = @ptrCast(@alignCast(data.?));
        var count: u64 = 0;
        _ = std.c.read(fd, std.mem.asBytes(&count), 8);
        const sink: Sink = .{ .host = self };
        const cancels = self.cancel_gen.load(.acquire);
        if (cancels != self.applied_cancel) {
            self.applied_cancel = cancels;
            if (self.text.cancel(sink)) self.restartIme();
        }
        self.request_lock.lock();
        const on = self.want_text;
        const caret = self.want_caret;
        const gen = self.want_gen;
        self.request_lock.unlock();
        if (gen == self.applied_gen) return 1;
        self.applied_gen = gen;
        if (on and !self.makeView()) return 1;
        _ = self.text.setOn(on, sink); // off: `enable` restarts the IME, which forgets the composition
        if (self.view) |v| {
            const args: [5]JValue = .{ .{ .z = @intFromBool(on) }, .{ .f = caret.x }, .{ .f = caret.y }, .{ .f = caret.width }, .{ .f = caret.height } };
            if (!self.jni().voidMethod(v, "enable", "(ZFFFF)V", &args)) log.err("text input: TextInput.enable failed", .{});
        }
        return 1;
    }

    /// The IME starts over, forgetting the composition wgz ended.
    fn restartIme(self: *HostWindow) void {
        const v = self.view orelse return;
        if (!self.jni().voidMethod(v, "restart", "()V", &.{})) log.err("text input: TextInput.restart failed", .{});
    }

    /// Makes the Java view, once: `dev.wgz.TextInput` from the app's class loader, its natives registered. False (logged) when
    /// it cannot, as in an APK without the class.
    fn makeView(self: *HostWindow) bool {
        if (self.view != null) return true;
        if (self.no_view) return false;
        self.no_view = true;
        const j = self.jni();
        if (!j.pushFrame(8)) return false;
        defer j.popFrame();
        const none: [1]JValue = .{.{ .j = 0 }};
        const loader = j.objectMethod(self.activity.clazz, "getClassLoader", "()Ljava/lang/ClassLoader;", &none) orelse return false;
        const name = j.call(167, fn (Jni.Env, [*:0]const u8) callconv(.c) Jni.Obj)(j.env, "dev.wgz.TextInput");
        if (j.threw() or name == null) return false;
        const cls = (j.objectMethod(loader, "loadClass", "(Ljava/lang/String;)Ljava/lang/Class;", &.{.{ .l = name }}) orelse null) orelse {
            log.warn("text input needs an APK built with text_input (no dev.wgz.TextInput class)", .{});
            return false;
        };
        const natives = [_]NativeMethod{
            .{ .name = "nativeConnect", .signature = "(J)I", .fn_ptr = &Natives.connect },
            .{ .name = "nativeCompose", .signature = "(JILjava/lang/String;I)V", .fn_ptr = &Natives.compose },
            .{ .name = "nativeCommit", .signature = "(JILjava/lang/String;)V", .fn_ptr = &Natives.commit },
            .{ .name = "nativeFinish", .signature = "(JI)V", .fn_ptr = &Natives.finish },
            .{ .name = "nativeSelect", .signature = "(JIII)V", .fn_ptr = &Natives.select },
        };
        const registered = j.call(215, fn (Jni.Env, Jni.Obj, [*]const NativeMethod, i32) callconv(.c) i32)(j.env, cls, &natives, natives.len);
        if (j.threw() or registered != 0) return false;
        const ctor = j.call(33, fn (Jni.Env, Jni.Obj, [*:0]const u8, [*:0]const u8) callconv(.c) Jni.Obj)(j.env, cls, "<init>", "(Landroid/app/Activity;J)V");
        if (j.threw() or ctor == null) return false;
        const args: [2]JValue = .{ .{ .l = self.activity.clazz }, .{ .j = @intCast(@intFromPtr(self)) } };
        const obj = j.call(30, fn (Jni.Env, Jni.Obj, Jni.Obj, [*]const JValue) callconv(.c) Jni.Obj)(j.env, cls, ctor, &args);
        if (j.threw() or obj == null) return false;
        self.view = j.call(21, fn (Jni.Env, Jni.Obj) callconv(.c) Jni.Obj)(j.env, obj);
        self.no_view = self.view == null;
        return self.view != null;
    }

    /// The Java view's natives: what the IME did to its connection, on the main thread. `host` is the `HostWindow`, which the
    /// view stops calling once `onDestroy` detaches it.
    const Natives = struct {
        fn host(h: i64) *HostWindow {
            return @ptrFromInt(@as(usize, @intCast(h)));
        }

        fn connect(_: Jni.Env, _: Jni.Obj, h: i64) callconv(.c) i32 {
            const self = host(h);
            return @bitCast(self.text.connect(Sink{ .host = self }));
        }

        fn compose(env: Jni.Env, _: Jni.Obj, h: i64, gen: i32, str: Jni.Obj, new_cursor: i32) callconv(.c) void {
            const self = host(h);
            var buf: [text.max_units]u16 = undefined;
            const units = (Jni{ .env = env }).stringUnits(str, &buf, alloc) orelse return;
            defer if (units.ptr != &buf) alloc.free(units);
            self.text.compose(@bitCast(gen), units, new_cursor, Sink{ .host = self });
        }

        fn commit(env: Jni.Env, _: Jni.Obj, h: i64, gen: i32, str: Jni.Obj) callconv(.c) void {
            const self = host(h);
            var buf: [text.max_units]u16 = undefined;
            const units = (Jni{ .env = env }).stringUnits(str, &buf, alloc) orelse return;
            defer if (units.ptr != &buf) alloc.free(units);
            self.text.commit(@bitCast(gen), units, Sink{ .host = self });
        }

        fn finish(_: Jni.Env, _: Jni.Obj, h: i64, gen: i32) callconv(.c) void {
            const self = host(h);
            self.text.finish(@bitCast(gen), Sink{ .host = self });
        }

        fn select(_: Jni.Env, _: Jni.Obj, h: i64, gen: i32, from: i32, to: i32) callconv(.c) void {
            const self = host(h);
            self.text.select(@bitCast(gen), from, to, Sink{ .host = self });
        }
    };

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
                    .flags = @bitCast(AKeyEvent_getFlags(e)),
                    .time_ns = AKeyEvent_getEventTime(e),
                    .char = keyChar(self.activity, AInputEvent_getDeviceId(e), AKeyEvent_getKeyCode(e), state),
                };
                if (self.record_input) log.info("key action {d} keycode {d} scan {d} meta 0x{x} repeat {d} flags 0x{x} char {d}", .{ r.action, r.keycode, r.scancode, r.meta, r.repeat, r.flags, r.char });
                handled = @intFromBool(self.keyboard.translate(r, Sink{ .host = self }));
                if (handled != 0) self.text.key(r, Sink{ .host = self });
            }
            AInputQueue_finishEvent(queue, e, handled);
        }
        self.pointers.flush(Sink{ .host = self });
        return 1;
    }
};

extern "android" fn ALooper_prepare(opts: c_int) ?*anyopaque;

test "HostWindow.start that cannot spawn the app's thread leaves nothing registered" {
    const looper = ALooper_prepare(0); // the test thread's own, standing in for the activity's main thread
    try std.testing.expect(looper != null);
    var callbacks = std.mem.zeroes(Callbacks);
    var activity = std.mem.zeroInit(Activity, .{ .callbacks = &callbacks, .sdk_version = 35 });
    const App = struct {
        fn run(_: *HostWindow) void {}
    };
    gpu.fault.reset();
    defer gpu.fault.reset();
    gpu.fault.failNextOf(.thread);
    // A recycled fd number would still be polled for the freed host: note which one the request fd gets.
    const probe = std.c.eventfd(0, 0);
    _ = std.c.close(probe);
    try std.testing.expectError(error.SystemResources, HostWindow.start(&activity, App.run));
    try std.testing.expectEqual(@as(?*anyopaque, null), activity.instance);
    try std.testing.expectEqual(std.mem.zeroes(Callbacks), callbacks);
    try std.testing.expectEqual(@as(c_int, 0), ALooper_removeFd(looper, probe)); // not registered any more
}
