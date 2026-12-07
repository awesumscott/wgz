//! Android demo (`android-demo`, `test-android-apk`, `test-android-window`): the native side of an APK whose one activity is
//! `android.app.NativeActivity`, through `wgz.android.exportActivity`. It renders a blue frame with a white square near the
//! window's top-left corner on whatever window the activity has, so a screenshot shows whether the frame is upright, and logs
//! what `test-android-window` waits for under the tag `wgz_demo`:
//!
//! - `native side up on <impl>, instance ok` once its device exists;
//! - `rendering <w>x<h> on device <id>, frame <n>` each time the frame loop configures the window's surface, where `<id>` names
//!   the device (the same across windows: the device survives them) and `<n>` counts the frames drawn since the app started;
//! - `metrics <w>x<h>, scale <s>, refresh <ns> ns, safe area ...` for each metrics event, `window gone` when the activity loses
//!   its window (HOME), and `closing, frame <n>` when the system finishes it;
//! - `pointer <phase> <id> <kind> <x>,<y> buttons <bits> wheel <x>,<y>` for each pointer event, `key <phase> <key> char <code
//!   point> mods <bits> repeat <bool>` for each key event and `focus <bool>` for each focus change.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const android = wgz.android;

/// Logcat through wgz's sink; the demo's lines are under the tag `wgz_demo`.
pub const std_options: std.Options = .{ .logFn = android.logFn };

const log = std.log.scoped(.wgz_demo);

comptime {
    android.exportActivity(App);
}

/// The side of the white square, in pixels: 256 RGBA texels a row, a multiple of `writeTexture`'s 256-byte row alignment.
const square = 256;
const white: [square * square * 4]u8 = @splat(0xFF);

/// What the frames share: the count of frames drawn, kept for the whole run.
const State = struct {
    frames: std.atomic.Value(u64) = .init(0),
};

fn onFrame(userdata: ?*anyopaque, f: *wgz.frame_loop.Frame) anyerror!void {
    const state: *State = @ptrCast(@alignCast(userdata.?));
    const enc = try f.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = 0.1, .g = 0.2, .b = 0.8, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    f.queue.submit(&.{cb});
    // The square at an eighth of the width and a quarter of the height from the top-left corner, clear of the status bar.
    const x = f.width / 8;
    const y = f.height / 4;
    if (x + square <= f.width and y + square <= f.height) {
        f.queue.writeTexture(.{ .texture = f.texture, .origin = .{ .x = x, .y = y } }, &white, .{ .bytes_per_row = square * 4, .rows_per_image = square }, .{ .width = square, .height = square });
    }
    _ = state.frames.fetchAdd(1, .monotonic);
}

const App = struct {
    pub fn main(host: *android.HostWindow) !void {
        const instance = try gpu.Instance.init();
        defer instance.deinit();
        const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
        defer adapter.deinit();
        var loop: wgz.frame_loop.FrameLoop = .{};
        const device = try adapter.requestDevice(instance, .{ .on_error = wgz.frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
        defer device.deinit();
        log.info("native side up on {t}, instance ok", .{gpu.impl});

        var state: State = .{};
        host.attachLoop(&loop, .{
            .instance = instance,
            .adapter = adapter,
            .device = device,
            .usage = .{ .render_attachment = true, .copy_dst = true },
            .on_frame = onFrame,
            .userdata = &state,
        });
        defer host.detachLoop();

        while (host.pump()) {
            while (host.input.pop()) |ev| switch (ev) {
                .metrics => |m| if (m.width == 0) log.info("window gone", .{}) else {
                    const s = m.safeArea();
                    log.info("metrics {d}x{d}, scale {d:.3}, refresh {d} ns, safe area {d}x{d} at {d},{d}", .{ m.width, m.height, m.scale, m.refresh_ns, s.width, s.height, s.x, s.y });
                },
                .key => |k| log.info("key {t} {t} char {d} mods {d} repeat {}", .{ k.phase, k.key, k.char, @as(u8, @bitCast(k.mods)), k.repeat }),
                .focus => |f| log.info("focus {}", .{f}),
                .pointer => |p| log.info("pointer {t} {d} {t} {d:.0},{d:.0} buttons {d} wheel {d},{d}", .{ p.phase, p.id, p.kind, p.x, p.y, @as(u8, @bitCast(p.buttons)), p.wheel_x, p.wheel_y }),
                else => {},
            };
            while (loop.pollEvent()) |ev| switch (ev) {
                .reconfigured => |r| log.info("rendering {d}x{d} on device {x}, frame {d}", .{ r.width, r.height, @intFromPtr(device.handle), state.frames.load(.monotonic) }),
                .frame_error => |e| log.err("frame error {s}", .{e}),
                .gpu_error => log.err("gpu error {s}", .{ev.gpuMessage()}),
                else => {},
            };
            host.wait(100);
        }
        log.info("closing, frame {d}", .{state.frames.load(.monotonic)});
    }
};
