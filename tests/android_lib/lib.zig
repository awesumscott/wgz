//! A shared library over wgz's Android helpers and its GPU layer, built for Android so `elf_imports` can check that every symbol it
//! imports is defined by a library it names in `DT_NEEDED` (Android refuses to load it otherwise). It is checked, never run.
const wgz = @import("wgz");

/// Logcat through wgz's sink.
pub const std_options: @import("std").Options = .{ .logFn = wgz.android.logFn };

/// Takes and drops a reference on `window`, after logging, so the library imports `ANativeWindow_*` and the log functions.
export fn wgz_android_lib_touch(window: *anyopaque) void {
    @import("std").log.info("touch", .{});
    wgz.android.acquireWindow(window);
    wgz.android.releaseWindow(window);
}

/// Creates and releases an instance, so the library holds the webgpu.h implementation and what it imports.
export fn wgz_android_lib_instance() bool {
    const inst = wgz.gpu.Instance.init() catch return false;
    inst.deinit();
    return true;
}

/// The standalone activity, so the library imports what `exportActivity` and `HostWindow` call (the activity, window,
/// configuration, looper and input queue functions).
const App = struct {
    pub fn main(host: *wgz.android.HostWindow) !void {
        while (host.pump()) host.wait(100);
    }
};

comptime {
    wgz.android.exportActivity(App);
}

/// The embedded shape, so the library imports what `ChildSurface` calls.
export fn wgz_android_lib_child(window: *anyopaque) void {
    var child: wgz.android.ChildSurface = .init(.{});
    child.windowCreated(window);
    child.windowDestroyed(window);
    child.deinit();
}
