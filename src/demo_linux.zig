//! `zig build demo-linux [-- seconds [--inject]]`: a top-level X11 window with a wgz child surface, cleared to an animated
//! colour by the frame loop on its own thread, while the window thread pumps events, follows resizes and logs what arrives. The
//! window needs `DISPLAY` (a desktop, WSLg's `:0` or an Xvfb). An X server without a compositor discards a window's contents
//! when it is covered: the demo turns `Expose` into `FrameLoop.invalidate`, so it repaints.
//!
//! With `--inject` the demo checks itself, for unattended runs: it fails (exit code 1) unless the metrics followed each of its
//! three resizes within the call and the run was long enough to make them all. Pointer and keyboard injection come with those
//! slices.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const linux = wgz.linux;
const sync = wgz.sync;

fn onFrame(_: ?*anyopaque, f: *wgz.frame_loop.Frame) anyerror!void {
    const t = f.time_s;
    const r = 0.5 + 0.5 * @sin(t * 2.0);
    const g = 0.5 + 0.5 * @sin(t * 2.0 + 2.1);
    const b = 0.5 + 0.5 * @sin(t * 2.0 + 4.2);
    const enc = try f.device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(f.view, .{ .r = r, .g = g, .b = b, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    f.queue.submit(&.{cb});
}

/// The window thread's hooks: metrics go to the loop's size slot, damage owes it a frame.
const Hooks = struct {
    loop: *wgz.frame_loop.FrameLoop,
    fn onMetrics(ctx: ?*anyopaque, m: wgz.input.Metrics) void {
        const self: *Hooks = @ptrCast(@alignCast(ctx.?));
        self.loop.resize(m);
    }
    fn onDamage(ctx: ?*anyopaque) void {
        const self: *Hooks = @ptrCast(@alignCast(ctx.?));
        self.loop.invalidate();
    }
};

fn logEvent(ev: wgz.input.InputEvent) void {
    switch (ev) {
        .metrics => |m| std.debug.print("metrics {d}x{d} scale={d:.2}\n", .{ m.width, m.height, m.scale }),
        else => std.debug.print("input {s}\n", .{@tagName(ev)}),
    }
}

fn logLoopEvent(ev: wgz.frame_loop.Event) void {
    switch (ev) {
        .reconfigured => |r| std.debug.print("loop: surface configured {d}x{d} ({s})\n", .{ r.width, r.height, @tagName(r.reason) }),
        .surface_problem => |p| std.debug.print("loop: surface problem {s}\n", .{@tagName(p)}),
        .frame_error => |e| std.debug.print("loop: frame error {s}\n", .{e}),
        .gpu_error => std.debug.print("loop: gpu error {s}\n", .{ev.gpuMessage()}),
        else => std.debug.print("loop: {s}\n", .{@tagName(ev)}),
    }
}

pub fn main(init: std.process.Init) !void {
    const alloc = init.gpa;
    var seconds: f64 = 5;
    var do_inject = false;
    var it = try init.minimal.args.iterateAllocator(alloc);
    defer it.deinit();
    _ = it.next();
    while (it.next()) |a| {
        if (std.mem.eql(u8, a, "--inject")) do_inject = true else if (std.fmt.parseFloat(f64, a)) |v| {
            seconds = v;
        } else |_| {}
    }

    const host = try linux.HostWindow.create(alloc, "wgz demo-linux", 800, 500, true, .auto);
    defer host.destroy();
    const child = try linux.ChildWindow.create(alloc, .{ .host = host }, .{ .width = 800, .height = 500 });
    defer child.destroy();
    host.attach(child);

    var loop: wgz.frame_loop.FrameLoop = .{};
    var hooks: Hooks = .{ .loop = &loop };
    child.setMetricsHook(Hooks.onMetrics, &hooks);
    child.setDamageHook(Hooks.onDamage, &hooks);

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = child.createSurface(instance) catch |e| {
        std.debug.print("no Vulkan surface for the window ({s}): is libxcb.so.1 installed?\n", .{@errorName(e)});
        return e;
    };
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = gpu.default_backend });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = wgz.frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;
    std.debug.print("adapter: {s}, surface format {s}\n", .{ adapter.info().name(), @tagName(fmt) });

    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = child.metrics(), .on_frame = onFrame, .input = &child.input });
    try loop.start();
    defer loop.deinit();

    const start = sync.nowNs();
    var resize_step: usize = 0;
    var ok = true;
    const resizes = [_][2]u32{ .{ 640, 400 }, .{ 1000, 640 }, .{ 480, 320 } };
    while (host.pump()) {
        if (host.takeCloseRequest()) break; // accept it: the cleanup below destroys the window
        const t: f64 = @as(f64, @floatFromInt(sync.nowNs() - start)) / 1e9;
        if (t > seconds) break;
        if (resize_step < resizes.len and t > 0.8 + @as(f64, @floatFromInt(resize_step)) * 0.9) {
            const size = resizes[resize_step];
            std.debug.print("host: resize client to {d}x{d}\n", .{ size[0], size[1] });
            host.resizeClient(size[0], size[1]);
            const m = child.metrics();
            if (do_inject and (m.width != size[0] or m.height != size[1])) {
                std.debug.print("FAIL: metrics {d}x{d} after resizing to {d}x{d}\n", .{ m.width, m.height, size[0], size[1] });
                ok = false;
            }
            resize_step += 1;
        }
        while (child.input.pop()) |ev| logEvent(ev);
        while (loop.pollEvent()) |ev| logLoopEvent(ev);
        host.wait(4);
    }
    loop.stop();
    while (loop.pollEvent()) |ev| logLoopEvent(ev);
    std.debug.print("done: {d} frames\n", .{loop.frameCount()});
    if (do_inject) {
        if (resize_step < resizes.len) {
            std.debug.print("FAIL: ran {d:.1} s, too short for the three resizes (needs about 3 s)\n", .{seconds});
            ok = false;
        }
        if (!ok) return error.InjectFailed;
        std.debug.print("inject: PASS\n", .{});
    }
}
