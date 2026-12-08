//! wgz: generic Zig GPU/platform layer over the standard `webgpu.h`.
const std = @import("std");
const builtin = @import("builtin");

const is_linux_desktop = builtin.target.os.tag == .linux and !builtin.target.abi.isAndroid();

/// Thin idiomatic API (devices, buffers, textures, pipelines, command encoding).
pub const gpu = @import("gpu.zig");

/// Asynchronous GPU timestamps: a ring of query sets and readback buffers, results a frame or two late.
pub const gpu_timer = @import("gpu_timer.zig");

/// Floating-origin helpers: f64 positions minus an f64 camera origin, rounded to f32 at upload.
pub const origin = @import("origin.zig");

/// Surface-less device and readback helpers for tests and offline rendering (native only).
pub const headless = if (gpu.is_wasm) struct {} else @import("headless.zig");

/// Acid-style scenes (grids of one-feature tiles), their comparator and references; every target renders the same commands.
pub const acid = @import("acid.zig");

/// A self-check of GPU timestamps (a timed compute pass inside a timed frame) that the native tests and the web demo both run.
pub const timing_check = @import("timing_check.zig");

/// A self-check of occlusion queries (a covered draw resolves to zero, an uncovered one to nonzero) that the native tests and the
/// web demo both run.
pub const occlusion_check = @import("occlusion_check.zig");

/// Native driver of the acid scenes: blocking readback and PNG output (native only).
pub const acid_native = if (gpu.is_wasm) struct {} else @import("acid_native.zig");

/// Pointer events, metrics and the thread-safe input queue (platform-neutral): the `wgz_input` module, which a dependent may also
/// take without wgz (`src/input/`, a package of its own).
pub const input = @import("wgz_input");

/// Threading primitives (bounded queue, spin lock) shared by input and the frame loop (`wgz_input.sync`).
pub const sync = input.sync;

/// The idle-gating answer (`TickResult`) shared by the native frame loop and the web host.
pub const tick = @import("tick.zig");

/// Presentable window surface: configure, acquire, present (native only).
pub const surface = if (gpu.is_wasm) struct {} else @import("surface.zig");

/// Render-thread frame loop with thread-safe command and event queues (native only).
pub const frame_loop = if (gpu.is_wasm) struct {} else @import("frame_loop.zig");

/// Win32 child-window surface with WM_POINTER input (Windows only).
pub const win32 = if (builtin.target.os.tag == .windows) @import("surface_win32.zig") else struct {};
/// Linux windows on X11, the counterpart of `win32` (Linux only, not Android).
pub const linux = if (is_linux_desktop) @import("linux/window.zig") else struct {};
/// Synthetic multi-touch injection for tests and demos (Windows only).
pub const touch_inject = if (builtin.target.os.tag == .windows) @import("touch_inject_win32.zig") else struct {};
/// Android: the standalone activity (`exportActivity`, `HostWindow`), window references and a logcat sink for `std.log` (Android
/// only).
pub const android = if (builtin.target.abi.isAndroid()) @import("android.zig") else struct {};
/// Browser host: canvas surface, input queue, app entry exports (wasm only).
pub const web = if (gpu.is_wasm) @import("web/web.zig") else struct {};

/// Raw translated `webgpu.h` (plus wgpu-native's `wgpu.h` on native targets).
pub const c = gpu.c;

// A port build is one compilation with the tests: the port's exports replace wgpu-native's library, and it shares `gpu.fault`.
comptime {
    if (gpu.impl == .port) _ = @import("wgz_port");
}

test {
    std.testing.refAllDecls(gpu);
    _ = @import("origin.zig");
    _ = @import("gpu_timer.zig");
    _ = @import("gpu_tests.zig");
    _ = @import("png.zig");
    _ = acid;
    if (!gpu.is_wasm) _ = @import("acid_tests.zig");
    _ = @import("fault_tests.zig");
    _ = @import("port/wgsl/wgsl.zig");
    _ = @import("shader_abi_tests.zig");
    _ = @import("spirv_naga_tests.zig");
    if (!gpu.is_wasm) _ = @import("spirv_exec_tests.zig");
    _ = tick;
    if (!gpu.is_wasm) _ = @import("frame_loop.zig");
    if (!gpu.is_wasm) _ = @import("surface.zig");
    _ = @import("android/lifecycle.zig");
    _ = @import("android/motion.zig");
    _ = @import("android/keys.zig");
    _ = @import("android/text.zig");
    if (builtin.target.abi.isAndroid()) {
        _ = @import("android.zig");
        _ = @import("android_tests.zig");
    }
    if (!gpu.is_wasm) {
        _ = @import("linux/keysym.zig");
        _ = @import("linux/compose.zig");
    }
    if (is_linux_desktop) {
        _ = @import("linux/x11_tests.zig");
        _ = @import("linux/window_tests.zig");
        _ = @import("linux/x11_xkb_tests.zig");
        _ = @import("linux/window_keys_tests.zig");
        _ = @import("linux/window_text_tests.zig");
        _ = @import("linux/ime_tests.zig");
        _ = @import("linux/window_ime_tests.zig");
        _ = @import("linux/frame_loop_tests.zig");
        _ = @import("linux/x11_xi2_tests.zig");
        _ = @import("linux/testing_tests.zig");
        _ = @import("linux/x11_randr_tests.zig");
        _ = @import("linux/wheel_tests.zig");
    }
    if (builtin.target.os.tag == .windows) {
        _ = @import("surface_win32_tests.zig");
        _ = @import("frame_loop_win32_tests.zig");
    }
}
