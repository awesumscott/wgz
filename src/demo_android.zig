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
//!   point> mods <bits> repeat <bool>` for each key event and `focus <bool>` for each focus change;
//! - `text <hex>` for each `text` event, and `preedit <hex>.<hex>... <start>..<end>` (code points, the cursor in bytes) or
//!   `preedit -` (the empty one) for each `preedit`.
//!
//! The APK is built with text input. The system property `debug.wgz.demo` drives it (read about every 100 ms): `on` turns it on
//! with the caret at 100,300 (4 x 60 pixels), `moved` moves the caret to 200,500, `off` turns text input off, each new value
//! `cancel<n>` cancels the composition, and `quit` returns from `main`, which finishes the activity. The demo logs `control
//! <value>` when it acts on one.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const android = wgz.android;

/// Logcat through wgz's sink; the demo's lines are under the tag `wgz_demo`.
pub const std_options: std.Options = .{ .logFn = android.logFn };

const log = std.log.scoped(.wgz_demo);

extern "c" fn __system_property_get(name: [*:0]const u8, value: [*]u8) c_int;

/// Acts on a new value of `debug.wgz.demo` (see the file comment); `last` holds the value acted on. False for `quit`.
fn control(host: *android.HostWindow, last: *[92]u8, last_len: *usize) bool {
    var value: [92]u8 = undefined; // PROP_VALUE_MAX
    const len: usize = @intCast(@max(0, __system_property_get("debug.wgz.demo", &value)));
    const v = value[0..len];
    if (std.mem.eql(u8, v, last[0..last_len.*])) return true;
    @memcpy(last[0..len], v);
    last_len.* = len;
    if (std.mem.eql(u8, v, "on")) {
        host.setTextInput(true, .{ .x = 100, .y = 300, .width = 4, .height = 60 });
    } else if (std.mem.eql(u8, v, "moved")) {
        host.setTextInput(true, .{ .x = 200, .y = 500, .width = 4, .height = 60 });
    } else if (std.mem.eql(u8, v, "off")) {
        host.setTextInput(false, .{});
    } else if (std.mem.startsWith(u8, v, "cancel")) {
        host.cancelComposition();
    } else if (!std.mem.eql(u8, v, "quit")) return true;
    log.info("control {s}", .{v});
    return !std.mem.eql(u8, v, "quit");
}

/// Logs a `preedit` as its code points in hex and its cursor in bytes.
fn logPreedit(p: *const wgz.input.Preedit) void {
    if (p.isEmpty()) return log.info("preedit -", .{});
    var buf: [wgz.input.max_preedit_bytes * 7]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var it = (std.unicode.Utf8View.init(p.text()) catch return).iterator();
    var first = true;
    while (it.nextCodepoint()) |cp| : (first = false) w.print("{s}{x}", .{ if (first) "" else ".", cp }) catch return;
    const c = p.cursor orelse wgz.input.PreeditRange{ .start = 0, .end = 0 };
    log.info("preedit {s} {d}..{d}", .{ w.buffered(), c.start, c.end });
}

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

/// The app's thread while the loop renders (`HostWindow.withLoop`): logs input and the loop's events, acts on `debug.wgz.demo`, and
/// returns on `quit` or when the activity finishes.
fn run(host: *android.HostWindow, loop: *wgz.frame_loop.FrameLoop, device: gpu.Device, state: *const State) void {
    var last: [92]u8 = undefined;
    var last_len: usize = 0;
    while (host.pump()) {
        if (!control(host, &last, &last_len)) break;
        while (host.input.pop()) |ev| switch (ev) {
            .metrics => |m| if (m.width == 0) log.info("window gone", .{}) else {
                const s = m.safeArea();
                log.info("metrics {d}x{d}, scale {d:.3}, refresh {d} ns, safe area {d}x{d} at {d},{d}", .{ m.width, m.height, m.scale, m.refresh_ns, s.width, s.height, s.x, s.y });
            },
            .key => |k| log.info("key {t} {t} char {d} mods {d} repeat {}", .{ k.phase, k.key, k.char, @as(u8, @bitCast(k.mods)), k.repeat }),
            .focus => |f| log.info("focus {}", .{f}),
            .text => |cp| log.info("text {x}", .{cp}),
            .preedit => |*p| logPreedit(p),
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
        host.withLoop(&loop, .{
            .instance = instance,
            .adapter = adapter,
            .device = device,
            .usage = .{ .render_attachment = true, .copy_dst = true },
            .on_frame = onFrame,
            .userdata = &state,
        }, run, .{ host, &loop, device, &state });
        log.info("closing, frame {d}", .{state.frames.load(.monotonic)});
    }
};
