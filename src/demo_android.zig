//! Android packaging demo (`android-demo`, `test-android-apk`): the native side of an APK whose one activity is
//! `android.app.NativeActivity`. It logs one line to logcat when the activity is created, and one when its window is, taking and
//! dropping a reference on it. The activity, window and lifecycle proper are slice W2 (docs/design/android.md).
const std = @import("std");
const wgz = @import("wgz");

/// Logcat through wgz's sink; the demo's lines are under the tag `wgz_demo`.
pub const std_options: std.Options = .{ .logFn = wgz.android.logFn };

const log = std.log.scoped(.wgz_demo);

/// `ANativeActivityCallbacks` up to the last member the demo sets (`<android/native_activity.h>`); the framework zeroes them
/// before `ANativeActivity_onCreate`.
const Callbacks = extern struct {
    onStart: ?*const anyopaque,
    onResume: ?*const anyopaque,
    onSaveInstanceState: ?*const anyopaque,
    onPause: ?*const anyopaque,
    onStop: ?*const anyopaque,
    onDestroy: ?*const anyopaque,
    onWindowFocusChanged: ?*const anyopaque,
    onNativeWindowCreated: ?*const fn (activity: *Activity, window: *anyopaque) callconv(.c) void,
};

/// The head of `ANativeActivity`.
const Activity = extern struct {
    callbacks: *Callbacks,
};

/// NativeActivity's entry point: logs the line `test-android-apk` waits for, with the webgpu.h implementation and whether an
/// instance could be created.
export fn ANativeActivity_onCreate(activity: *Activity, saved_state: ?*anyopaque, saved_state_size: usize) void {
    _ = saved_state;
    _ = saved_state_size;
    const instance_ok = if (wgz.gpu.Instance.init()) |inst| blk: {
        inst.deinit();
        break :blk true;
    } else |_| false;
    log.info("native side up on {t}, instance {s}", .{ wgz.gpu.impl, if (instance_ok) "ok" else "failed" });
    activity.callbacks.onNativeWindowCreated = windowCreated;
}

fn windowCreated(_: *Activity, window: *anyopaque) callconv(.c) void {
    wgz.android.acquireWindow(window);
    defer wgz.android.releaseWindow(window);
    log.info("window created", .{});
}
