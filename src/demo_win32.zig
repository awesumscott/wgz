//! `zig build demo-win32 [-- seconds [--inject]]`: top-level parent window + wgz child surface,
//! cleared to an animated colour while pointer, key, text and focus events are logged. Type into the
//! window to see keys; text input is switched on and off by the demo itself (`--inject` does it around
//! its typing). With `--inject` the demo drives itself with synthetic touch, mouse and keyboard input
//! so the input paths can be checked unattended.
const std = @import("std");
const wgz = @import("wgz");
const gpu = wgz.gpu;
const win32 = wgz.win32;
const sync = wgz.sync;

const POINT = extern struct { x: i32, y: i32 };
const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const POINTER_INFO = extern struct {
    pointerType: u32,
    pointerId: u32,
    frameId: u32,
    pointerFlags: u32,
    sourceDevice: ?*anyopaque,
    hwndTarget: ?*anyopaque,
    ptPixelLocation: POINT,
    ptHimetricLocation: POINT,
    ptPixelLocationRaw: POINT,
    ptHimetricLocationRaw: POINT,
    dwTime: u32,
    historyCount: u32,
    InputData: i32,
    dwKeyStates: u32,
    PerformanceCount: u64,
    ButtonChangeType: u32,
};
const POINTER_TOUCH_INFO = extern struct {
    pointerInfo: POINTER_INFO,
    touchFlags: u32,
    touchMask: u32,
    rcContact: RECT,
    rcContactRaw: RECT,
    orientation: u32,
    pressure: u32,
};
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "user32" fn ClientToScreen(win32.HWND, *POINT) callconv(.winapi) i32;
extern "user32" fn SetCursorPos(i32, i32) callconv(.winapi) i32;
extern "user32" fn mouse_event(u32, i32, i32, i32, usize) callconv(.winapi) void;
extern "user32" fn SendInput(u32, [*]const INPUT, i32) callconv(.winapi) u32;
extern "user32" fn SetForegroundWindow(win32.HWND) callconv(.winapi) i32;

const KEYBDINPUT = extern struct { wVk: u16 = 0, wScan: u16, dwFlags: u32, time: u32 = 0, dwExtraInfo: usize = 0 };
/// `INPUT` of type keyboard; the union is as large as MOUSEINPUT, hence the tail.
const INPUT = extern struct { type: u32 = 1, ki: KEYBDINPUT, _tail: [8]u8 = @splat(0) };
const KEYEVENTF_EXTENDEDKEY = 0x1;
const KEYEVENTF_KEYUP = 0x2;
const KEYEVENTF_UNICODE = 0x4;
const KEYEVENTF_SCANCODE = 0x8;

fn sendKey(scan: u16, extended: bool, up: bool) void {
    const ev: INPUT = .{ .ki = .{ .wScan = scan, .dwFlags = KEYEVENTF_SCANCODE | (if (extended) @as(u32, KEYEVENTF_EXTENDEDKEY) else 0) | (if (up) @as(u32, KEYEVENTF_KEYUP) else 0) } };
    if (SendInput(1, @ptrCast(&ev), @sizeOf(INPUT)) != 1) std.debug.print("SendInput failed, GetLastError={d}\n", .{GetLastError()});
}

/// Press and release the key at `scan`.
fn tap(scan: u16, extended: bool) void {
    sendKey(scan, extended, false);
    sendKey(scan, extended, true);
}

/// Types one UTF-16 code unit as a Unicode packet, the way an on-screen keyboard or IME injects text.
fn typeUnit(unit: u16) void {
    for ([_]u32{ 0, KEYEVENTF_KEYUP }) |up| {
        const ev: INPUT = .{ .ki = .{ .wScan = unit, .dwFlags = KEYEVENTF_UNICODE | up } };
        _ = SendInput(1, @ptrCast(&ev), @sizeOf(INPUT));
    }
}

const caret: wgz.input.Rect = .{ .x = 40, .y = 60, .width = 2, .height = 18 };

const POINTER_TYPE_INFO = extern struct { type: u32, touchInfo: POINTER_TOUCH_INFO };
extern "user32" fn DestroySyntheticPointerDevice(?*anyopaque) callconv(.winapi) void;
extern "user32" fn CreateSyntheticPointerDevice(u32, u32, u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn InjectSyntheticPointerInput(?*anyopaque, [*]const POINTER_TYPE_INFO, u32) callconv(.winapi) i32;
var touch_dev: ?*anyopaque = null;

fn touch(id: u32, x: i32, y: i32, flags: u32) void {
    var t = std.mem.zeroes(POINTER_TYPE_INFO);
    t.type = 2;
    t.touchInfo.pointerInfo.pointerType = 2;
    t.touchInfo.pointerInfo.pointerId = id;
    t.touchInfo.pointerInfo.pointerFlags = flags;
    t.touchInfo.pointerInfo.ptPixelLocation = .{ .x = x, .y = y };
    t.touchInfo.pointerInfo.ptPixelLocationRaw = .{ .x = x, .y = y };
    t.touchInfo.touchMask = 1 | 2 | 4;
    t.touchInfo.orientation = 90;
    t.touchInfo.pressure = 512;
    t.touchInfo.rcContact = .{ .left = x - 2, .top = y - 2, .right = x + 2, .bottom = y + 2 };
    t.touchInfo.rcContactRaw = t.touchInfo.rcContact;
    if (InjectSyntheticPointerInput(touch_dev, @ptrCast(&t), 1) == 0) std.debug.print("InjectSyntheticPointerInput failed, GetLastError={d}\n", .{GetLastError()});
}

/// Fires synthetic touch and mouse input at the centre of `child`, spread over a few frames.
fn inject(child: *win32.ChildWindow, step: u32) void {
    var p: POINT = .{ .x = @intCast(child.metrics().width / 2), .y = @intCast(child.metrics().height / 2) };
    _ = ClientToScreen(child.hwnd, &p);
    const DOWN = 0x1 | 0x2 | 0x4 | 0x10000;
    const UPD = 0x2 | 0x4 | 0x20000;
    const UP = 0x40000;
    switch (step) {
        0 => {
            touch_dev = CreateSyntheticPointerDevice(2, 2, 3);
            if (touch_dev == null) std.debug.print("CreateSyntheticPointerDevice failed, GetLastError={d}\n", .{GetLastError()});
        },
        1 => touch(0, p.x, p.y, DOWN),
        2 => touch(0, p.x + 10, p.y + 5, UPD),
        3 => touch(0, p.x + 20, p.y + 10, UP),
        4 => {
            DestroySyntheticPointerDevice(touch_dev);
            _ = SetCursorPos(p.x, p.y);
        },
        5 => mouse_event(0x0002, 0, 0, 0, 0), // left down
        6 => mouse_event(0x0001, 6, 3, 0, 0), // relative move
        7 => mouse_event(0x0004, 0, 0, 0, 0), // left up
        8 => mouse_event(0x0800, 0, 0, 120, 0), // wheel
        // Keyboard, scan-code based. Text input is off here, so the key arrives but no text.
        9 => {
            child.setTextInput(false, caret);
            tap(0x1E, false); // A
        },
        // Text input on: the same key now also yields 'a'; Shift+B gives 'B' with the shift modifier.
        10 => {
            child.setTextInput(true, caret);
            tap(0x1E, false);
            sendKey(0x2A, false, false);
            tap(0x30, false); // B
            sendKey(0x2A, false, true);
        },
        // Extended keys (right arrow, numpad 6, numpad Enter, Enter) are keys only; Enter's CR is filtered out of the text.
        11 => {
            tap(0x4D, true);
            tap(0x4D, false);
            tap(0x1C, true);
            tap(0x1C, false);
        },
        // Unicode packets: an accented letter, and an emoji as a surrogate pair that must come out as one text event.
        12 => {
            typeUnit(0x00E9);
            typeUnit(0xD83D);
            typeUnit(0xDE00);
        },
        13 => child.setTextInput(false, caret),
        // Multi-touch: a device for 80 contacts, then 80 contacts down, three update reports, 80 up.
        14 => multi_inj = wgz.touch_inject.Injector.create(multi_contacts) catch |e| {
            std.debug.print("multitouch: device for {d} contacts failed: {s} {s} GetLastError={d}\n", .{ multi_contacts, @errorName(e), wgz.touch_inject.last_failure.call, wgz.touch_inject.last_failure.code });
            return;
        },
        15...19 => {
            var inj = multi_inj orelse return;
            const phase: wgz.touch_inject.Phase = if (step == 15) .down else if (step == 19) .up else .update;
            var cs: [multi_contacts]wgz.touch_inject.Contact = undefined;
            for (&cs, 0..) |*c, i| {
                var q: POINT = .{ .x = 20 + @as(i32, @intCast(i % 10)) * 40 + @as(i32, @intCast(step - 15)), .y = 20 + @as(i32, @intCast(i / 10)) * 30 };
                _ = ClientToScreen(child.hwnd, &q);
                c.* = .{ .id = @intCast(i), .x = q.x, .y = q.y, .phase = phase };
            }
            inj.frame(&cs) catch |e| std.debug.print("multitouch: injecting {d} contacts failed: {s} {s} GetLastError={d}\n", .{ cs.len, @errorName(e), wgz.touch_inject.last_failure.call, wgz.touch_inject.last_failure.code });
        },
        else => {},
    }
}

/// Contacts the demo's multi-touch injection uses.
const multi_contacts = 80;
const inject_steps = 20;
var multi_inj: ?wgz.touch_inject.Injector = null;

/// Counts the touch contacts that arrive from step 15 on: distinct ids with one down and one up each.
const MultiTally = struct {
    ids: [multi_contacts * 2]u32 = undefined,
    n: usize = 0,
    downs: usize = 0,
    ups: usize = 0,
    moves: usize = 0,
    cancels: usize = 0,

    fn add(self: *MultiTally, e: wgz.input.PointerEvent) void {
        if (e.kind != .touch) return;
        switch (e.phase) {
            .down => {
                self.downs += 1;
                if (std.mem.indexOfScalar(u32, self.ids[0..self.n], e.id) == null and self.n < self.ids.len) {
                    self.ids[self.n] = e.id;
                    self.n += 1;
                }
            },
            .up => self.ups += 1,
            .move => self.moves += 1,
            .cancel => self.cancels += 1,
            else => {},
        }
    }
};

fn logEvent(ev: wgz.input.InputEvent) void {
    switch (ev) {
        .pointer => |e| std.debug.print("pointer id={d} {s} {s} at ({d:.0},{d:.0}) buttons={d} contact={} pressure={d:.2} wheel=({d:.1},{d:.1})\n", .{ e.id, @tagName(e.kind), @tagName(e.phase), e.x, e.y, @as(u8, @bitCast(e.buttons)), e.in_contact, e.pressure, e.wheel_x, e.wheel_y }),
        .metrics => |m| std.debug.print("metrics {d}x{d} scale={d:.2}\n", .{ m.width, m.height, m.scale }),
        .key => |k| std.debug.print("key {s} {s}{s} mods={d} t={d}\n", .{ @tagName(k.key), @tagName(k.phase), if (k.repeat) " (repeat)" else "", @as(u8, @bitCast(k.mods)), k.time_ms }),
        .text => |cp| std.debug.print("text U+{X:0>4}\n", .{cp}),
        .preedit => |p| std.debug.print("preedit \"{s}\" cursor={any}\n", .{ p.text(), p.cursor }),
        .focus => |f| std.debug.print("focus {s}\n", .{if (f) "gained" else "lost"}),
        .close_request => std.debug.print("close request\n", .{}),
    }
}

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

const Hook = struct {
    loop: *wgz.frame_loop.FrameLoop,
    fn onMetrics(ctx: ?*anyopaque, m: wgz.input.Metrics) void {
        const self: *Hook = @ptrCast(@alignCast(ctx.?));
        self.loop.resize(m);
    }
};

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
    var seconds_given = false;
    var do_inject = false;
    var backend: gpu.BackendType = gpu.default_backend;
    var fallback = false;
    var it = try init.minimal.args.iterateAllocator(alloc);
    defer it.deinit();
    _ = it.next();
    while (it.next()) |a| {
        if (std.mem.eql(u8, a, "--inject")) do_inject = true else if (std.mem.eql(u8, a, "--vulkan")) backend = .vulkan else if (std.mem.eql(u8, a, "--d3d12")) backend = .d3d12 else if (std.mem.eql(u8, a, "--warp")) {
            fallback = true;
        } else if (std.fmt.parseFloat(f64, a)) |v| {
            seconds = v;
            seconds_given = true;
        } else |_| {}
    }

    if (do_inject and !seconds_given) seconds = 10; // the injected script alone takes about 6 s
    win32.setProcessPerMonitorDpiAware();
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz demo-win32"), 800, 500, true);
    defer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 800, .height = 500, .keyboard = true, .preedit = true });
    defer child.destroy();
    host.attach(child);
    _ = SetForegroundWindow(host.hwnd);

    var loop: wgz.frame_loop.FrameLoop = .{};
    var hook: Hook = .{ .loop = &loop };
    child.setMetricsHook(Hook.onMetrics, &hook);

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    defer surf.deinit();
    const adapter = try instance.requestAdapter(.{ .backend_type = backend, .force_fallback_adapter = fallback });
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{ .on_error = wgz.frame_loop.FrameLoop.gpuErrorCallback, .on_error_ctx = &loop });
    defer device.deinit();
    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;
    std.debug.print("adapter: {s} ({t}), surface format {s}\n", .{ adapter.info().name(), adapter.info().backend, @tagName(fmt) });

    loop.init(.{ .surface = surf, .device = device, .format = fmt, .metrics = child.metrics(), .on_frame = onFrame, .input = &child.input });
    try loop.start();
    defer loop.deinit();

    // From here this thread only pumps messages, drains events and resizes the parent window.
    const start = sync.nowNs();
    var inject_step: u32 = 0;
    var tally: MultiTally = .{};
    var next_inject = start + 1_200_000_000;
    var resize_step: usize = 0;
    const resizes = [_][2]u32{ .{ 640, 400 }, .{ 1000, 640 }, .{ 480, 320 } };
    while (host.pump()) {
        if (host.takeCloseRequest()) break; // accept it: the cleanup below destroys the window
        const now = sync.nowNs();
        const t: f64 = @as(f64, @floatFromInt(now - start)) / 1e9;
        if (t > seconds) break;
        if (resize_step < resizes.len and t > 0.8 + @as(f64, @floatFromInt(resize_step)) * 0.9) {
            std.debug.print("host: resize client to {d}x{d}\n", .{ resizes[resize_step][0], resizes[resize_step][1] });
            host.resizeClient(resizes[resize_step][0], resizes[resize_step][1]);
            resize_step += 1;
        }
        if (do_inject and now >= next_inject and inject_step < inject_steps) {
            inject(child, inject_step);
            inject_step += 1;
            // The multi-touch reports follow each other on a digitizer-like period: Windows lifts a contact not refreshed for about 100 ms.
            next_inject = now + (if (inject_step > 14) @as(u64, 16_000_000) else 150_000_000);
        }
        while (child.input.pop()) |ev| {
            if (inject_step > 15) switch (ev) {
                .pointer => |e| if (e.kind == .touch) {
                    tally.add(e);
                    continue;
                },
                else => {},
            };
            logEvent(ev);
        }
        while (loop.pollEvent()) |ev| logLoopEvent(ev);
        sync.sleepMs(4);
    }
    loop.stop();
    while (loop.pollEvent()) |ev| logLoopEvent(ev);
    std.debug.print("done: {d} frames\n", .{loop.frameCount()});
    if (multi_inj) |*inj| inj.destroy(); // only now: destroying a digitizer drops the events it still has in flight
    if (do_inject and inject_step >= inject_steps) {
        const q = &child.input;
        const consistent = tally.n == tally.downs and tally.downs == tally.ups and tally.cancels == 0 and q.dropped() == 0 and q.lostTransitions() == 0;
        const full = consistent and tally.n == multi_contacts;
        // A machine without a touch digitizer delivered at most 2 injected simultaneous contacts: report it, do not fail.
        const verdict = if (full) "PASS" else if (consistent) "LIMITED (the machine delivered fewer injected contacts than 80; every delivered one had its down and up)" else "FAIL";
        std.debug.print("multitouch: {d} contacts: distinct ids={d} downs={d} ups={d} moves={d} cancels={d} queue dropped={d} lost transitions={d} coalesced={d}: {s}\n", .{ multi_contacts, tally.n, tally.downs, tally.ups, tally.moves, tally.cancels, q.dropped(), q.lostTransitions(), q.coalesced(), verdict });
        if (!consistent) return error.MultiTouchFailed;
    }
}
