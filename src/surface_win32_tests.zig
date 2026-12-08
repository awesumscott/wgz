//! Windows-only tests: a hidden parent window with a child surface, no user interaction.
const std = @import("std");
const gpu = @import("gpu.zig");
const Headless = @import("headless.zig");
const win32 = @import("surface_win32.zig");
const input = @import("wgz_input");
const sync = @import("wgz_input").sync;
const touch_inject = @import("touch_inject_win32.zig");

extern "user32" fn SendMessageW(win32.HWND, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn PostMessageW(?win32.HWND, u32, usize, isize) callconv(.winapi) i32;
extern "user32" fn IsWindow(?win32.HWND) callconv(.winapi) i32;
extern "user32" fn SetFocus(?win32.HWND) callconv(.winapi) ?win32.HWND;
extern "user32" fn GetFocus() callconv(.winapi) ?win32.HWND;
extern "user32" fn GetActiveWindow() callconv(.winapi) ?win32.HWND;
extern "user32" fn GetForegroundWindow() callconv(.winapi) ?win32.HWND;
extern "user32" fn GetKeyboardState(*[256]u8) callconv(.winapi) i32;
extern "user32" fn SetKeyboardState(*const [256]u8) callconv(.winapi) i32;

const WM_KEYDOWN = input.wm.keydown;
const WM_KEYUP = input.wm.keyup;
const WM_SYSKEYDOWN = input.wm.syskeydown;
const WM_SYSKEYUP = input.wm.syskeyup;
const WM_CHAR = input.wm.char;
const WM_SYSCHAR = input.wm.syschar;
const WM_SYSDEADCHAR = input.wm.sysdeadchar;
const WM_SETFOCUS = input.wm.setfocus;
const WM_KILLFOCUS = input.wm.killfocus;

/// lParam of a key message: repeat count 1, scan code, extended flag, previous-state (bit 30) and transition (bit 31).
fn keyLParam(scan: u8, extended: bool, was_down: bool, up: bool) isize {
    var l: usize = 1 | (@as(usize, scan) << 16);
    if (extended) l |= 1 << 24;
    if (was_down) l |= 1 << 30;
    if (up) l |= 1 << 31;
    return @bitCast(l);
}

const Rig = struct {
    host: *win32.HostWindow,
    child: *win32.ChildWindow,

    fn init() !Rig {
        return initOpts(true);
    }

    /// A visible host `w` x `h` with a child filling it, so injected touch lands on the child.
    fn initVisible(w: u32, h: u32) !Rig {
        win32.setProcessPerMonitorDpiAware(); // injected coordinates are physical pixels
        const alloc = std.testing.allocator;
        const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz touch test"), w, h, true);
        errdefer host.destroy();
        const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = w, .height = h });
        host.attach(child);
        // Above the person's other windows for the test's duration (touch goes to the window under the point).
        _ = SetWindowPos(host.hwnd, @ptrFromInt(@as(usize, @bitCast(@as(isize, -1)))), 0, 0, 0, 0, 0x1 | 0x2 | 0x10); // NOSIZE | NOMOVE | NOACTIVATE
        _ = SetForegroundWindow(host.hwnd);
        var r: Rig = .{ .host = host, .child = child };
        r.drain();
        return r;
    }

    fn initOpts(keyboard: bool) !Rig {
        const alloc = std.testing.allocator;
        const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz key test"), 200, 120, false);
        errdefer host.destroy();
        const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 200, .height = 120, .keyboard = keyboard });
        host.attach(child);
        var r: Rig = .{ .host = host, .child = child };
        r.drain();
        return r;
    }

    fn deinit(self: *Rig) void {
        self.child.destroy();
        self.host.destroy();
    }

    /// Discards queued events, pumping first so posted messages are seen.
    fn drain(self: *Rig) void {
        _ = self.host.pump();
        while (self.child.input.pop()) |_| {}
    }

    fn send(self: *Rig, msg: u32, w: usize, l: isize) void {
        _ = SendMessageW(self.child.hwnd, msg, w, l);
    }

    fn popKey(self: *Rig) !input.KeyEvent {
        const ev = self.child.input.pop() orelse return error.NoEvent;
        return switch (ev) {
            .key => |k| k,
            else => error.NotAKeyEvent,
        };
    }

    fn popText(self: *Rig) !u21 {
        const ev = self.child.input.pop() orelse return error.NoEvent;
        return switch (ev) {
            .text => |t| t,
            else => error.NotATextEvent,
        };
    }

    fn popFocus(self: *Rig) !bool {
        const ev = self.child.input.pop() orelse return error.NoEvent;
        return switch (ev) {
            .focus => |f| f,
            else => error.NotAFocusEvent,
        };
    }

    /// Real keyboard focus is the OS's to grant: a process that is not the foreground one (the person at the machine is
    /// in another app) may be refused activation, so SetFocus does nothing. Tests that need the child to really hold
    /// focus call this after the attempt and skip, with the reason printed, when Windows refused.
    fn skipUnlessChildFocused(self: *Rig, what: []const u8) !void {
        if (GetFocus() == self.child.hwnd) return;
        std.debug.print("skipping: Windows did not grant focus for \"{s}\" (focus={?}, active={?}, foreground={?}, child={?})\n", .{ what, GetFocus(), GetActiveWindow(), GetForegroundWindow(), self.child.hwnd });
        return error.SkipZigTest;
    }

    fn expectEmpty(self: *Rig) !void {
        try std.testing.expect(self.child.input.pop() == null);
    }
};

test "hidden parent + child: window metrics and surface configure/acquire/present" {
    const alloc = std.testing.allocator;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz test"), 320, 200, false);
    defer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 320, .height = 200 });
    defer child.destroy();
    host.attach(child);

    var m = child.metrics();
    try std.testing.expectEqual(@as(u32, 320), m.width);
    try std.testing.expectEqual(@as(u32, 200), m.height);
    try std.testing.expect(m.scale >= 1.0);

    // WM_SIZE reaches the child and is published to the queue.
    host.resizeClient(400, 240);
    _ = host.pump();
    m = child.metrics();
    try std.testing.expectEqual(@as(u32, 400), m.width);
    try std.testing.expectEqual(@as(u32, 240), m.height);
    var saw_metrics = false;
    while (child.input.pop()) |ev| switch (ev) {
        .metrics => |mm| if (mm.width == 400 and mm.height == 240) {
            saw_metrics = true;
        },
        else => {},
    };
    try std.testing.expect(saw_metrics);

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    defer surf.deinit();
    const adapter = try Headless.requestAdapter(instance);
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();
    const queue = device.queue();
    defer queue.deinit();

    const fmt = surf.preferredFormat(adapter) orelse return error.NoFormat;
    try std.testing.expect(surf.supportsPresentMode(adapter, .fifo));
    surf.configure(.{ .device = device, .format = fmt, .width = m.width, .height = m.height });

    const frame = surf.acquire();
    defer frame.deinit();
    try std.testing.expect(frame.status == .ok or frame.status == .suboptimal);
    const tex = frame.texture.?;
    try std.testing.expectEqual(@as(u32, 400), tex.width());
    try std.testing.expectEqual(@as(u32, 240), tex.height());
    const view = try tex.createView(.{});
    defer view.deinit();
    const enc = try device.createCommandEncoder(null);
    defer enc.deinit();
    const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(view, .{ .r = 0.1, .g = 0.4, .b = 0.8, .a = 1 })} });
    pass.end();
    pass.deinit();
    const cb = try enc.finish();
    defer cb.deinit();
    queue.submit(&.{cb});
    surf.present();
}

extern "user32" fn PrintWindow(win32.HWND, *anyopaque, u32) callconv(.winapi) i32;
extern "gdi32" fn CreateCompatibleDC(?*anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn CreateDIBSection(?*anyopaque, *const BitmapInfoHeader, u32, *?*anyopaque, ?*anyopaque, u32) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn SelectObject(*anyopaque, *anyopaque) callconv(.winapi) ?*anyopaque;
extern "gdi32" fn DeleteObject(*anyopaque) callconv(.winapi) i32;
extern "gdi32" fn DeleteDC(*anyopaque) callconv(.winapi) i32;
extern "dwmapi" fn DwmGetCompositionTimingInfo(?win32.HWND, *[dwm_timing_info_size]u8) callconv(.winapi) i32;
extern "kernel32" fn Sleep(u32) callconv(.winapi) void;

const BitmapInfoHeader = extern struct { size: u32 = @sizeOf(BitmapInfoHeader), width: i32, height: i32, planes: u16 = 1, bit_count: u16 = 32, compression: u32 = 0, size_image: u32 = 0, x_ppm: i32 = 0, y_ppm: i32 = 0, clr_used: u32 = 0, clr_important: u32 = 0 };

/// `DWM_TIMING_INFO`, packed: `cbSize`, then `cFrame` (frames composed) at byte 56.
const dwm_timing_info_size = 292;

/// Frames the desktop compositor composed in `ms` milliseconds; null when DWM does not say.
fn composedIn(ms: u32) ?u64 {
    var info: [dwm_timing_info_size]u8 = @splat(0);
    std.mem.writeInt(u32, info[0..4], dwm_timing_info_size, .little);
    if (DwmGetCompositionTimingInfo(null, &info) < 0) return null;
    const before = std.mem.readInt(u64, info[56..64], .little);
    Sleep(ms);
    if (DwmGetCompositionTimingInfo(null, &info) < 0) return null;
    return std.mem.readInt(u64, info[56..64], .little) - before;
}

/// The pixel at the centre of `hwnd`'s client area as `PrintWindow` (`PW_CLIENTONLY | PW_RENDERFULLCONTENT`) reads it, `0xRRGGBB`.
fn printedCentre(hwnd: win32.HWND, w: u32, h: u32) !u32 {
    const dc = CreateCompatibleDC(null) orelse return error.NoDc;
    defer _ = DeleteDC(dc);
    var bits: ?*anyopaque = null;
    const bmp = CreateDIBSection(null, &.{ .width = @intCast(w), .height = -@as(i32, @intCast(h)) }, 0, &bits, null, 0) orelse return error.NoBitmap;
    defer _ = DeleteObject(bmp);
    const old = SelectObject(dc, bmp) orelse return error.NoBitmap;
    defer _ = SelectObject(dc, old);
    if (PrintWindow(hwnd, dc, 1 | 2) == 0) return error.PrintWindowFailed;
    const px: [*]const u32 = @ptrCast(@alignCast(bits.?));
    return px[(h / 2) * w + w / 2] & 0xFF_FFFF;
}

test "present: a capture of the window (PrintWindow) right after present holds the frame just presented, frame after frame" {
    // A compositor that composes a few frames a second (a desktop whose display is off) makes PrintWindow wait for it, which
    // hides what this measures: skipped there, with the rate it measured.
    const composed = composedIn(250) orelse return error.SkipZigTest;
    if (composed < 5) {
        std.debug.print("skipping: DWM composed {d} frames in 250 ms, too few to measure what a capture right after present holds\n", .{composed});
        return error.SkipZigTest;
    }
    win32.setProcessPerMonitorDpiAware(); // PrintWindow's bitmap in physical pixels, unscaled
    const alloc = std.testing.allocator;
    const w = 160;
    const h = 120;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz capture test"), w, h, true);
    defer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = w, .height = h });
    defer child.destroy();
    host.attach(child);
    _ = host.pump();

    const instance = try gpu.Instance.init();
    defer instance.deinit();
    const surf = try child.createSurface(instance);
    defer surf.deinit();
    const adapter = try Headless.requestAdapter(instance);
    defer adapter.deinit();
    const device = try adapter.requestDevice(instance, .{});
    defer device.deinit();
    const queue = device.queue();
    defer queue.deinit();
    surf.configure(.{ .device = device, .format = .bgra8_unorm, .width = w, .height = h });

    const frames = 60;
    var stale: u32 = 0;
    for (0..frames) |n| {
        const i: u32 = @intCast(n);
        _ = host.pump();
        const rgb = [3]u32{ (i * 53 + 17) % 256, (i * 101 + 3) % 256, (i * 29 + 200) % 256 };
        const frame = surf.acquire();
        defer frame.deinit();
        const view = try (frame.texture orelse return error.NoTexture).createView(.{});
        defer view.deinit();
        const enc = try device.createCommandEncoder(null);
        defer enc.deinit();
        const colour: gpu.Color = .{ .r = @as(f64, @floatFromInt(rgb[0])) / 255, .g = @as(f64, @floatFromInt(rgb[1])) / 255, .b = @as(f64, @floatFromInt(rgb[2])) / 255, .a = 1 };
        const pass = try enc.beginRenderPass(.{ .color_attachments = &.{gpu.RenderPassColorAttachment.clear(view, colour)} });
        pass.end();
        pass.deinit();
        const cb = try enc.finish();
        defer cb.deinit();
        queue.submit(&.{cb});
        surf.present();
        if (try printedCentre(host.hwnd, w, h) != rgb[0] << 16 | rgb[1] << 8 | rgb[2]) stale += 1;
    }
    errdefer std.debug.print("{d} of {d} captures right after present held an older frame (DWM composed {d} frames in 250 ms)\n", .{ stale, frames, composed });
    try std.testing.expectEqual(@as(u32, 0), stale);
}

test "keys: scan code and extended flag pick the physical key, phase and repeat come from lParam" {
    var rig = try Rig.init();
    defer rig.deinit();

    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    var k = try rig.popKey();
    try std.testing.expectEqual(input.Key.a, k.key);
    try std.testing.expectEqual(input.KeyPhase.down, k.phase);
    try std.testing.expect(!k.repeat);

    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, true, false));
    k = try rig.popKey();
    try std.testing.expect(k.phase == .down and k.repeat);

    rig.send(WM_KEYUP, 'A', keyLParam(0x1E, false, true, true));
    k = try rig.popKey();
    try std.testing.expect(k.key == .a and k.phase == .up and !k.repeat);

    // The virtual key is irrelevant: the same scan code is the same key on any layout.
    rig.send(WM_KEYDOWN, 'Q', keyLParam(0x1E, false, false, false));
    try std.testing.expectEqual(input.Key.a, (try rig.popKey()).key);

    // Extended pairs: arrow vs numpad 4, right ctrl, numpad enter.
    rig.send(WM_KEYDOWN, 0x25, keyLParam(0x4B, true, false, false));
    try std.testing.expectEqual(input.Key.arrow_left, (try rig.popKey()).key);
    rig.send(WM_KEYDOWN, 0x64, keyLParam(0x4B, false, false, false));
    try std.testing.expectEqual(input.Key.numpad4, (try rig.popKey()).key);
    rig.send(WM_KEYDOWN, 0x11, keyLParam(0x1D, true, false, false));
    try std.testing.expectEqual(input.Key.control_right, (try rig.popKey()).key);
    rig.send(WM_KEYDOWN, 0x0D, keyLParam(0x1C, true, false, false));
    try std.testing.expectEqual(input.Key.numpad_enter, (try rig.popKey()).key);
    rig.send(WM_KEYDOWN, 0x0D, keyLParam(0x1C, false, false, false));
    try std.testing.expectEqual(input.Key.enter, (try rig.popKey()).key);

    // The fake Shift Windows wraps around extended keys is dropped; an unknown scan code is unidentified.
    rig.send(WM_KEYDOWN, 0x10, keyLParam(0x2A, true, false, false));
    try rig.expectEmpty();
    rig.send(WM_KEYDOWN, 0xFF, keyLParam(0x7F, false, false, false));
    try std.testing.expectEqual(input.Key.unidentified, (try rig.popKey()).key);

    // Injected without a scan code: the key is recovered from the virtual key (right arrow is extended).
    rig.send(WM_KEYDOWN, 0x27, keyLParam(0, false, false, false));
    try std.testing.expectEqual(input.Key.arrow_right, (try rig.popKey()).key);
    rig.send(WM_KEYDOWN, 'Z', keyLParam(0, false, false, false));
    try std.testing.expectEqual(input.Key.z, (try rig.popKey()).key);
    // KEYEVENTF_UNICODE input (VK_PACKET) is text only.
    rig.send(WM_KEYDOWN, 0xE7, keyLParam(0, false, false, false));
    try rig.expectEmpty();
}

test "keys: system keys are queued too and reach DefWindowProc" {
    var rig = try Rig.init();
    defer rig.deinit();
    // Alt+A (context code bit 29 set, as for Alt-modified keys).
    const alt: isize = keyLParam(0x1E, false, false, false) | (1 << 29);
    rig.send(WM_SYSKEYDOWN, 'A', alt);
    var k = try rig.popKey();
    try std.testing.expect(k.key == .a and k.phase == .down);
    rig.send(WM_SYSKEYUP, 'A', alt | (1 << 31) | (1 << 30));
    k = try rig.popKey();
    try std.testing.expect(k.key == .a and k.phase == .up);
    try rig.expectEmpty();
}

test "keys: modifier state is read from the thread's key state" {
    var rig = try Rig.init();
    defer rig.deinit();
    var saved: [256]u8 = undefined;
    _ = GetKeyboardState(&saved);
    defer _ = SetKeyboardState(&saved);

    var st = saved;
    st[0x10] = 0x80; // VK_SHIFT down
    st[0x11] = 0x80; // VK_CONTROL down
    st[0x14] = 0x01; // VK_CAPITAL toggled
    _ = SetKeyboardState(&st);
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    const k = try rig.popKey();
    try std.testing.expect(k.mods.shift and k.mods.ctrl and k.mods.caps);
    try std.testing.expect(!k.mods.alt and !k.mods.super);

    _ = SetKeyboardState(&saved);
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    const plain = try rig.popKey();
    try std.testing.expect(!plain.mods.shift and !plain.mods.ctrl);
}

extern "user32" fn LoadKeyboardLayoutW([*:0]const u16, u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn MapVirtualKeyExW(u32, u32, ?*anyopaque) callconv(.winapi) u32;
extern "user32" fn ToUnicodeEx(vk: u32, scan: u32, state: *const [256]u8, buf: [*]u16, n: i32, flags: u32, hkl: ?*anyopaque) callconv(.winapi) i32;

const MAPVK_VSC_TO_VK = 1;
const KLF_NOTELLSHELL = 0x80;

/// The keyboard layout `klid` ("0000040C" is French), loaded into the process without activating it. Null when this machine
/// does not have it.
fn loadLayout(comptime klid: []const u8) ?*anyopaque {
    const hkl = LoadKeyboardLayoutW(std.unicode.utf8ToUtf16LeStringLiteral(klid), KLF_NOTELLSHELL);
    if (hkl == null) std.debug.print("skipping: keyboard layout {s} is not installed\n", .{klid});
    return hkl;
}

/// Clears a dead key left pending in the session's keyboard state (by an earlier failed run, say) by typing a space through
/// `layout` the consuming way; a no-op when none is. The dead-key state is shared by the whole input session, so key char
/// tests start and end with this.
fn flushDead(layout: ?*anyopaque) void {
    const st: [256]u8 = @splat(0);
    var buf: [8]u16 = undefined;
    _ = ToUnicodeEx(0x20, 0x39, &st, &buf, buf.len, 0, layout);
}

const Held = struct {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    caps: bool = false,
};

/// Presses the key at `scan` (extended `ext`) under `layout`, with `held` modifiers in the thread's key state, and returns
/// the event; the virtual key is what that layout makes of the scan code, as Windows would in the message.
fn press(rig: *Rig, layout: ?*anyopaque, scan: u8, ext: bool, held: Held, up: bool) !input.KeyEvent {
    var saved: [256]u8 = undefined;
    _ = GetKeyboardState(&saved);
    defer _ = SetKeyboardState(&saved);
    var st: [256]u8 = @splat(0);
    if (held.shift) st[0x10] = 0x80;
    if (held.shift) st[0xA0] = 0x80;
    if (held.ctrl) st[0x11] = 0x80;
    if (held.ctrl) st[0xA2] = 0x80;
    if (held.alt) st[0x12] = 0x80;
    if (held.alt) st[0xA4] = 0x80;
    if (held.caps) st[0x14] = 0x01;
    _ = SetKeyboardState(&st);
    rig.child.char_layout = layout;
    const vk = MapVirtualKeyExW(scan, MAPVK_VSC_TO_VK, layout);
    rig.send(if (up) WM_KEYUP else WM_KEYDOWN, vk, keyLParam(scan, ext, up, up));
    return rig.popKey();
}

fn expectChar(want: u21, k: input.KeyEvent) !void {
    try std.testing.expectEqual(want, k.char);
}

test "key char: US layout gives the shifted or unshifted character, the base character under Ctrl, and none for non-printing keys" {
    const us = loadLayout("00000409") orelse return error.SkipZigTest;
    flushDead(us);
    defer flushDead(us);
    var rig = try Rig.init();
    defer rig.deinit();

    try expectChar('a', try press(&rig, us, 0x1E, false, .{}, false));
    try expectChar('A', try press(&rig, us, 0x1E, false, .{ .shift = true }, false));
    try expectChar('A', try press(&rig, us, 0x1E, false, .{ .caps = true }, false));
    try expectChar('a', try press(&rig, us, 0x1E, false, .{ .caps = true, .shift = true }, false));
    try expectChar('1', try press(&rig, us, 0x02, false, .{}, false));
    try expectChar('!', try press(&rig, us, 0x02, false, .{ .shift = true }, false));
    try expectChar(' ', try press(&rig, us, 0x39, false, .{}, false));
    try expectChar('[', try press(&rig, us, 0x1A, false, .{}, false));
    try expectChar('{', try press(&rig, us, 0x1A, false, .{ .shift = true }, false));
    // Numpad digit with NumLock off (the thread's state here) is the Insert/arrow key; the operator keys always type.
    try expectChar('+', try press(&rig, us, 0x4E, false, .{}, false));
    // Ctrl does not turn the key into a control code: the DOM's `key` is the base character.
    var k = try press(&rig, us, 0x2E, false, .{ .ctrl = true }, false);
    try expectChar('c', k);
    try std.testing.expect(k.key == .c);
    try expectChar('C', try press(&rig, us, 0x2E, false, .{ .ctrl = true, .shift = true }, false));
    // Alt alone keeps the character; Ctrl+Alt on a layout with no AltGr level falls back to the plain character.
    try expectChar('a', try press(&rig, us, 0x1E, false, .{ .alt = true }, false));
    try expectChar('a', try press(&rig, us, 0x1E, false, .{ .ctrl = true, .alt = true }, false));
    // Up carries it too, from the state at that time.
    try expectChar('a', try press(&rig, us, 0x1E, false, .{}, true));
    // Keys that type nothing.
    for ([_]struct { u8, bool }{ .{ 0x1C, false }, .{ 0x0F, false }, .{ 0x0E, false }, .{ 0x01, false }, .{ 0x4B, true }, .{ 0x3B, false }, .{ 0x2A, false }, .{ 0x1D, false }, .{ 0x38, false } }) |s| {
        k = try press(&rig, us, s[0], s[1], .{}, false);
        try std.testing.expectEqual(@as(u21, 0), k.char);
    }
}

test "key char: French layout puts its characters on other keys, shifted digits and AltGr levels included" {
    const fr = loadLayout("0000040C") orelse return error.SkipZigTest;
    flushDead(fr);
    defer flushDead(fr);
    var rig = try Rig.init();
    defer rig.deinit();

    const k = try press(&rig, fr, 0x10, false, .{}, false); // the physical Q key
    try std.testing.expect(k.key == .q);
    try expectChar('a', k);
    try expectChar('A', try press(&rig, fr, 0x10, false, .{ .shift = true }, false));
    try expectChar('&', try press(&rig, fr, 0x02, false, .{}, false));
    try expectChar('1', try press(&rig, fr, 0x02, false, .{ .shift = true }, false));
    try expectChar('a', try press(&rig, fr, 0x10, false, .{ .ctrl = true }, false));
    // AltGr arrives as Ctrl+Alt.
    const altgr: Held = .{ .ctrl = true, .alt = true };
    try expectChar('{', try press(&rig, fr, 0x05, false, altgr, false));
    try expectChar(0, try press(&rig, fr, 0x03, false, altgr, false)); // AltGr+2 is the dead tilde
    try expectChar('@', try press(&rig, fr, 0x0B, false, altgr, false));
    try expectChar(0x20AC, try press(&rig, fr, 0x12, false, altgr, false)); // the euro sign on AltGr+E
    try expectChar('A', try press(&rig, fr, 0x10, false, .{ .caps = true }, false));
}

test "key char: German layout swaps Y and Z and has sharp s" {
    const de = loadLayout("00000407") orelse return error.SkipZigTest;
    flushDead(de);
    defer flushDead(de);
    var rig = try Rig.init();
    defer rig.deinit();

    const z = try press(&rig, de, 0x15, false, .{}, false); // the physical Y key
    try std.testing.expect(z.key == .y);
    try expectChar('z', z);
    try expectChar('y', try press(&rig, de, 0x2C, false, .{}, false));
    try expectChar('Z', try press(&rig, de, 0x15, false, .{ .shift = true }, false));
    try expectChar(0xDF, try press(&rig, de, 0x0C, false, .{}, false));
    try expectChar('?', try press(&rig, de, 0x0C, false, .{ .shift = true }, false));
    try expectChar('@', try press(&rig, de, 0x10, false, .{ .ctrl = true, .alt = true }, false)); // AltGr+Q
    try expectChar('\\', try press(&rig, de, 0x0C, false, .{ .ctrl = true, .alt = true }, false)); // AltGr+sharp s
}

test "key char: a dead key reports none and leaves the dead-key state alone for the text path" {
    const fr = loadLayout("0000040C") orelse return error.SkipZigTest;
    flushDead(fr);
    defer flushDead(fr);
    var rig = try Rig.init();
    defer rig.deinit();

    const dead_scan = 0x1A; // the key right of P: dead circumflex on the French layout
    const e_scan = 0x12;
    var st: [256]u8 = @splat(0);
    var buf: [8]u16 = undefined;
    const e_vk = MapVirtualKeyExW(e_scan, MAPVK_VSC_TO_VK, fr);
    const dead_vk = MapVirtualKeyExW(dead_scan, MAPVK_VSC_TO_VK, fr);

    // Dead key: none, and `ToUnicodeEx` says "dead" (negative) when asked the way the pump's translation would, so the
    // layout does have one there.
    var k = try press(&rig, fr, dead_scan, false, .{}, false);
    try std.testing.expect(k.key == .bracket_left);
    try std.testing.expectEqual(@as(u21, 0), k.char);
    try std.testing.expect(ToUnicodeEx(dead_vk, dead_scan, &st, &buf, buf.len, 4, fr) < 0);

    // Arm the dead state exactly as TranslateMessage would, then press E through the surface: whatever it reports, it
    // must not have consumed the pending circumflex, so the system's own translation of E still composes.
    try std.testing.expect(ToUnicodeEx(dead_vk, dead_scan, &st, &buf, buf.len, 0, fr) < 0);
    k = try press(&rig, fr, e_scan, false, .{}, false);
    try std.testing.expect(k.char == 'e' or k.char == 0xEA);
    const n = ToUnicodeEx(e_vk, e_scan, &st, &buf, buf.len, 0, fr);
    try std.testing.expectEqual(@as(i32, 1), n);
    try std.testing.expectEqual(@as(u16, 0xEA), buf[0]); // e with circumflex: the pending dead key was still there

    // And pressing the dead key through the surface does not arm one: the next E is a plain e.
    _ = try press(&rig, fr, dead_scan, false, .{}, false);
    try std.testing.expectEqual(@as(i32, 1), ToUnicodeEx(e_vk, e_scan, &st, &buf, buf.len, 0, fr));
    try std.testing.expectEqual(@as(u16, 'e'), buf[0]);
}

test "key char: the layout defaults to the thread's own, and VK_PACKET stays text, not a key" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.child.char_layout = null;
    rig.send(WM_KEYDOWN, 0x0D, keyLParam(0x1C, false, false, false));
    const k = try rig.popKey();
    try std.testing.expect(k.key == .enter);
    try std.testing.expectEqual(@as(u21, 0), k.char);
    rig.send(WM_KEYDOWN, 0xE7, keyLParam(0, false, false, false));
    try rig.expectEmpty();
}

test "text: WM_CHAR is gated by setTextInput, filtered and assembled from surrogate pairs" {
    var rig = try Rig.init();
    defer rig.deinit();

    // Off by default: characters are dropped, keys are not affected.
    rig.send(WM_CHAR, 'a', keyLParam(0x1E, false, false, false));
    try rig.expectEmpty();

    rig.child.setTextInput(true, .{ .x = 10, .y = 20, .width = 2, .height = 16 });
    rig.send(WM_CHAR, 'a', 1);
    try std.testing.expectEqual(@as(u21, 'a'), try rig.popText());
    rig.send(WM_CHAR, 0xE9, 1);
    try std.testing.expectEqual(@as(u21, 0xE9), try rig.popText());
    rig.send(WM_CHAR, 0x4E2D, 1); // a BMP CJK character
    try std.testing.expectEqual(@as(u21, 0x4E2D), try rig.popText());

    // U+1F600 arrives as two WM_CHARs and becomes one codepoint.
    rig.send(WM_CHAR, 0xD83D, 1);
    try rig.expectEmpty();
    rig.send(WM_CHAR, 0xDE00, 1);
    try std.testing.expectEqual(@as(u21, 0x1F600), try rig.popText());

    // Control characters (Backspace, Tab, Enter, Esc, DEL, C1) are not text.
    for ([_]usize{ 0x00, 0x08, 0x09, 0x0A, 0x0D, 0x1B, 0x7F, 0x80, 0x85, 0x9F }) |c| rig.send(WM_CHAR, c, 1);
    try rig.expectEmpty();
    // Space is.
    rig.send(WM_CHAR, ' ', 1);
    try std.testing.expectEqual(@as(u21, ' '), try rig.popText());

    // Unpaired surrogates are dropped without disturbing the next character.
    rig.send(WM_CHAR, 0xDE00, 1);
    rig.send(WM_CHAR, 'b', 1);
    try std.testing.expectEqual(@as(u21, 'b'), try rig.popText());
    rig.send(WM_CHAR, 0xD83D, 1);
    rig.send(WM_CHAR, 'c', 1);
    try std.testing.expectEqual(@as(u21, 'c'), try rig.popText());
    try rig.expectEmpty();

    // Moving the caret while on keeps it on; the posted IME update is harmless.
    rig.child.setTextInput(true, .{ .x = 30, .y = 40, .width = 2, .height = 16 });
    rig.child.setTextInput(true, .{ .x = 31, .y = 40, .width = 2, .height = 16 });
    rig.drain();
    rig.send(WM_CHAR, 'd', 1);
    try std.testing.expectEqual(@as(u21, 'd'), try rig.popText());

    rig.child.setTextInput(false, .{});
    rig.drain();
    rig.send(WM_CHAR, 'e', 1);
    try rig.expectEmpty();
}

test "text: setTextInput from another thread is safe and applied by the window thread" {
    var rig = try Rig.init();
    defer rig.deinit();
    var done: std.atomic.Value(bool) = .init(false);
    const Worker = struct {
        fn run(child: *win32.ChildWindow, flag: *std.atomic.Value(bool)) void {
            for (0..200) |i| child.setTextInput(i % 2 == 0, .{ .x = @floatFromInt(i), .y = 5, .width = 2, .height = 12 });
            child.setTextInput(true, .{ .x = 7, .y = 8, .width = 2, .height = 12 });
            flag.store(true, .release);
        }
    };
    const t = try std.Thread.spawn(.{}, Worker.run, .{ rig.child, &done });
    while (!done.load(.acquire)) _ = rig.host.pump();
    t.join();
    rig.drain();
    rig.send(WM_CHAR, 'x', 1);
    try std.testing.expectEqual(@as(u21, 'x'), try rig.popText());
}

test "focus: WM_SETFOCUS and WM_KILLFOCUS are reported" {
    var rig = try Rig.init();
    defer rig.deinit();

    rig.send(WM_SETFOCUS, 0, 0);
    try std.testing.expect(try rig.popFocus());
    rig.send(WM_KILLFOCUS, 0, 0);
    try std.testing.expect(!(try rig.popFocus()));

    // A half-seen surrogate pair does not survive a focus loss.
    rig.child.setTextInput(true, .{});
    rig.send(WM_CHAR, 0xD83D, 1);
    rig.send(WM_KILLFOCUS, 0, 0);
    rig.send(WM_CHAR, 0xDE00, 1);
    _ = try rig.popFocus();
    try rig.expectEmpty();
    rig.child.setTextInput(false, .{});
}

test "focus: the host's WM_SETFOCUS hands focus to the child, which reports it (needs real focus, skipped when refused)" {
    var rig = try Rig.init();
    defer rig.deinit();
    // Establish activation by focusing the child directly, then move focus to the host: the host receives a genuine
    // WM_SETFOCUS and must hand it back to the child.
    for (0..3) |_| {
        _ = SetFocus(rig.child.hwnd);
        if (GetFocus() == rig.child.hwnd) break;
        _ = rig.host.pump(); // the first attempt in a process only starts the activation
    }
    try rig.skipUnlessChildFocused("focusing the child directly");
    rig.drain();
    _ = SetFocus(rig.host.hwnd);
    try rig.skipUnlessChildFocused("host WM_SETFOCUS forwarding");
    try std.testing.expect(!(try rig.popFocus()));
    try std.testing.expect(try rig.popFocus());
    try rig.expectEmpty();
}

test "focus: a pointer going down takes keyboard focus (focus part needs real focus, skipped when refused)" {
    var rig = try Rig.init();
    defer rig.deinit();
    // A bogus pointer id makes GetPointerInfo fail, so only the focus grab is observable; the legacy mouse path is real.
    rig.send(input.wm.pointerdown, 1, 0);
    rig.send(input.wm.lbuttondown, 1, 0x00050005);
    rig.send(input.wm.lbuttonup, 0, 0x00050005);
    var saw_down = false;
    for (0..3) |_| {
        while (rig.child.input.pop()) |ev| switch (ev) {
            .pointer => |p| if (p.phase == .down) {
                saw_down = true;
            },
            else => {},
        };
        if (GetFocus() == rig.child.hwnd) break;
        _ = rig.host.pump(); // the first focus attempt in a process only starts the activation: press again
        rig.send(input.wm.lbuttondown, 1, 0x00050005);
        rig.send(input.wm.lbuttonup, 0, 0x00050005);
    }
    try std.testing.expect(saw_down);
    try rig.skipUnlessChildFocused("pointer-down focus grab");
}

test "text: Alt+letter (WM_SYSCHAR, WM_SYSDEADCHAR) is swallowed and never text" {
    var rig = try Rig.init();
    defer rig.deinit();
    const alt: isize = keyLParam(0x1E, false, false, false) | (1 << 29);
    try std.testing.expectEqual(@as(isize, 0), SendMessageW(rig.child.hwnd, WM_SYSCHAR, 'a', alt));
    try std.testing.expectEqual(@as(isize, 0), SendMessageW(rig.child.hwnd, WM_SYSDEADCHAR, '`', alt));
    try rig.expectEmpty();
    rig.child.setTextInput(true, .{});
    try std.testing.expectEqual(@as(isize, 0), SendMessageW(rig.child.hwnd, WM_SYSCHAR, 'a', alt));
    try rig.expectEmpty();
    rig.child.setTextInput(false, .{});
}

test "focus: keys still down when focus is lost are released before the focus event" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.send(WM_KEYDOWN, 0x10, keyLParam(0x2A, false, false, false));
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, true, false)); // auto-repeat
    rig.send(WM_KEYDOWN, 'B', keyLParam(0x30, false, false, false));
    rig.send(WM_KEYUP, 'B', keyLParam(0x30, false, true, true));
    rig.drain();
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    rig.send(WM_KEYDOWN, 0x10, keyLParam(0x2A, false, false, false));
    while (rig.child.input.pop()) |_| {}
    rig.send(WM_KILLFOCUS, 0, 0);
    var k = try rig.popKey();
    try std.testing.expect(k.key == .a and k.phase == .up and !k.repeat);
    k = try rig.popKey();
    try std.testing.expect(k.key == .shift_left and k.phase == .up);
    try std.testing.expect(!(try rig.popFocus()));
    try rig.expectEmpty();
    // Nothing is left down: a second loss reports only the focus event.
    rig.send(WM_KILLFOCUS, 0, 0);
    try std.testing.expect(!(try rig.popFocus()));
    // A key released normally is not released again.
    rig.send(WM_KEYDOWN, 'C', keyLParam(0x2E, false, false, false));
    rig.send(WM_KEYUP, 'C', keyLParam(0x2E, false, true, true));
    _ = try rig.popKey();
    _ = try rig.popKey();
    rig.send(WM_KILLFOCUS, 0, 0);
    try std.testing.expect(!(try rig.popFocus()));
    try rig.expectEmpty();
}

test "keyboard off (the default): no focus grab, no key, text or focus events, setTextInput is a no-op" {
    var rig = try Rig.initOpts(false);
    defer rig.deinit();
    try std.testing.expect(GetFocus() != rig.child.hwnd);
    rig.send(input.wm.pointerdown, 1, 0);
    rig.send(input.wm.lbuttondown, 1, 0x00050005);
    rig.send(input.wm.lbuttonup, 0, 0x00050005);
    try std.testing.expect(GetFocus() != rig.child.hwnd);
    var saw_down = false;
    while (rig.child.input.pop()) |ev| switch (ev) {
        .pointer => |p| if (p.phase == .down) {
            saw_down = true;
        },
        else => try std.testing.expect(false),
    };
    try std.testing.expect(saw_down);

    rig.child.setTextInput(true, .{ .x = 1, .y = 2, .width = 3, .height = 4 });
    rig.drain();
    rig.send(WM_KEYDOWN, 'A', keyLParam(0x1E, false, false, false));
    rig.send(WM_KEYUP, 'A', keyLParam(0x1E, false, true, true));
    rig.send(WM_SYSKEYDOWN, 'A', keyLParam(0x1E, false, false, false) | (1 << 29));
    rig.send(WM_CHAR, 'a', 1);
    rig.send(WM_SETFOCUS, 0, 0);
    rig.send(WM_KILLFOCUS, 0, 0);
    try rig.expectEmpty();
    // The host does not forward its focus to a child that has the keyboard off.
    _ = SendMessageW(rig.host.hwnd, WM_SETFOCUS, 0, 0);
    try std.testing.expect(GetFocus() != rig.child.hwnd);
    try rig.expectEmpty();
}

extern "user32" fn SetForegroundWindow(win32.HWND) callconv(.winapi) i32;
extern "user32" fn SetWindowPos(win32.HWND, ?win32.HWND, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn WindowFromPoint(ScreenPoint) callconv(.winapi) ?win32.HWND;
const ScreenPoint = extern struct { x: i32, y: i32 };
extern "user32" fn ClientToScreen(win32.HWND, *ScreenPoint) callconv(.winapi) i32;

/// A screen point for the `col`-th of 10 columns and `row`-th of 8 rows of contacts inside the child's client area, shifted by `dx`.
fn contactAt(rig: *Rig, i: u32, dx: i32) touch_inject.Contact {
    var p: ScreenPoint = .{ .x = 20 + @as(i32, @intCast(i % 10)) * 60, .y = 15 + @as(i32, @intCast(i / 10)) * 45 };
    _ = ClientToScreen(rig.child.hwnd, &p);
    return .{ .id = i, .x = p.x + dx, .y = p.y, .phase = .update };
}

/// Injects one report of `n` contacts, all with `phase`, at offset `dx`, then pumps so the window procedure sees the pointer messages.
fn report(rig: *Rig, inj: *touch_inject.Injector, n: u32, phase: touch_inject.Phase, dx: i32) !void {
    var cs: [touch_inject.max_contacts]touch_inject.Contact = undefined;
    for (0..n) |i| {
        cs[i] = contactAt(rig, @intCast(i), dx);
        cs[i].phase = phase;
    }
    try deliver(rig, inj, cs[0..n]);
}

fn deliver(rig: *Rig, inj: *touch_inject.Injector, cs: []const touch_inject.Contact) !void {
    const n: u32 = @intCast(cs.len);
    if (WindowFromPoint(.{ .x = cs[0].x, .y = cs[0].y }) != rig.child.hwnd) {
        std.debug.print("skipping: another window covers the test window, so injected touch would not reach it\n", .{});
        return error.SkipZigTest;
    }
    const before = rig.child.input.pushedTotal();
    inj.frame(cs[0..n]) catch |e| {
        std.debug.print("touch injection of {d} contacts failed: {s} GetLastError={d}\n", .{ n, @errorName(e), touch_inject.last_failure.code });
        return e;
    };
    // Delivery is asynchronous, and Windows lifts an injected contact that is not refreshed for about 100 ms, so the next report
    // must follow on a short cadence like a real digitizer's. Down and update reports only pump for one such period; the
    // closing up report waits until its events have arrived and then nothing new comes for a while.
    var waited: u32 = 0;
    var quiet: u32 = 0;
    var seen = rig.child.input.pushedTotal();
    const cadence_ms = 8;
    while (if (cs[0].phase == .up) waited < 3000 and (rig.child.input.pushedTotal() - before < n or quiet < 50) else waited < cadence_ms) {
        sync.sleepMs(4);
        waited += 4;
        _ = rig.host.pump();
        const now = rig.child.input.pushedTotal();
        quiet = if (now == seen) quiet + 4 else 0;
        seen = now;
    }
}

/// Touch contacts as delivered, one slot per contact (a down to its up or cancel) in the order of their downs. A slot is not a
/// pointer id: Windows may give a later contact the id of one that ended.
const TouchTally = struct {
    const max = 4 * touch_inject.max_contacts;
    ids: [max]u32 = undefined,
    ups: [max]u32 = @splat(0),
    cancels: [max]u32 = @splat(0),
    moved: [max]bool = @splat(false),
    start_x: [max]f32 = @splat(0),
    last_x: [max]f32 = @splat(0),
    n: usize = 0,
    moves: usize = 0,
    /// Cancels of a pointer with no contact in progress.
    stray_cancels: usize = 0,

    fn downsSeen(self: *const TouchTally) usize {
        return self.n;
    }

    /// The slot of the contact in progress under pointer `id`, if there is one.
    fn current(self: *const TouchTally, id: u32) ?usize {
        var s = self.n;
        while (s > 0) {
            s -= 1;
            if (self.ids[s] == id) return if (self.ups[s] + self.cancels[s] == 0) s else null;
        }
        return null;
    }

    /// Adds one touch event at `x`; fails when it is out of order (a second down, or a move or up with no contact in progress).
    fn add(self: *TouchTally, id: u32, phase: input.PointerPhase, x: f32) !void {
        switch (phase) {
            .down => {
                if (self.current(id) != null) return error.SecondDown;
                if (self.n == max) return error.TooManyContacts;
                self.ids[self.n] = id;
                self.start_x[self.n] = x;
                self.n += 1;
            },
            .move => {
                const s = self.current(id) orelse return error.MoveWithoutDown;
                self.moves += 1;
                self.moved[s] = true;
                self.last_x[s] = x;
            },
            .up => self.ups[self.current(id) orelse return error.UpWithoutDown] += 1,
            .cancel => if (self.current(id)) |s| {
                self.cancels[s] += 1;
            } else {
                self.stray_cancels += 1;
            },
            else => {},
        }
    }

    /// Consumes the queue; fails when a touch event arrives out of order (see `add`).
    fn drain(self: *TouchTally, rig: *Rig) !void {
        _ = rig.host.pump();
        while (rig.child.input.pop()) |ev| switch (ev) {
            .pointer => |p| if (p.kind == .touch) try self.add(p.id, p.phase, p.x),
            else => {},
        };
    }
};

/// What Windows delivered to the touch rig's child window, recorded by `recordProc` ahead of wgz's window procedure. Under load
/// Windows lifts a contact whose injection was not refreshed in time and starts another at the next report, so how many contacts
/// a run has is Windows's to say; the tests hold wgz to delivering what Windows did (`expectAsSent`).
var sent: TouchTally = .{};
/// The first event `recordProc` could not add to `sent` (a window procedure cannot fail the test itself).
var sent_error: ?anyerror = null;
/// wgz's window procedure for the child, which `recordProc` calls on.
var wgz_proc: isize = 0;

const GWLP_WNDPROC = -4;
const WNDPROC = *const fn (win32.HWND, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn SetWindowLongPtrW(win32.HWND, i32, isize) callconv(.winapi) isize;
extern "user32" fn CallWindowProcW(WNDPROC, win32.HWND, u32, usize, isize) callconv(.winapi) isize;

fn recordProc(hwnd: win32.HWND, msg: u32, wparam: usize, lparam: isize) callconv(.winapi) isize {
    if (input.phaseFromPointerMessage(msg) != null) record: {
        // What `onPointer` reads for the same message.
        const id: u32 = @truncate(wparam & 0xFFFF);
        var pi: win32.POINTER_INFO = undefined;
        if (win32.GetPointerInfo(id, &pi) == 0 or input.kindFromWin(pi.pointerType) != .touch) break :record;
        const phase = input.phaseFromPointer(msg, pi.pointerFlags).?;
        sent.add(id, phase, @floatFromInt(pi.ptPixelLocation.x)) catch |e| {
            if (sent_error == null) sent_error = e;
        };
    }
    return CallWindowProcW(@ptrFromInt(@as(usize, @bitCast(wgz_proc))), hwnd, msg, wparam, lparam);
}

/// Starts recording into `sent` what Windows delivers to `rig`'s child, until `stopRecording`.
fn recordSent(rig: *Rig) void {
    sent = .{};
    sent_error = null;
    wgz_proc = SetWindowLongPtrW(rig.child.hwnd, GWLP_WNDPROC, @bitCast(@intFromPtr(&recordProc)));
}

fn stopRecording(rig: *Rig) void {
    _ = SetWindowLongPtrW(rig.child.hwnd, GWLP_WNDPROC, wgz_proc);
}

/// Checks that wgz delivered (`got`) every contact Windows did (`sent`), of which there are at least `n`: the same contacts in
/// the same order, each with its down, its up or cancel, and its latest move.
fn expectAsSent(got: *const TouchTally, n: usize) !void {
    try std.testing.expectEqual(@as(?anyerror, null), sent_error);
    // Fewer than n contacts reaching the window is Windows merging injected contacts, which `touchRig`'s probe skips for too.
    if (sent.n < n) {
        std.debug.print("skipping: Windows delivered {d} of the {d} injected contacts to the window\n", .{ sent.n, n });
        return error.SkipZigTest;
    }
    try std.testing.expectEqual(sent.n, got.n);
    try std.testing.expectEqual(sent.stray_cancels, got.stray_cancels);
    for (0..sent.n) |s| {
        try std.testing.expectEqual(sent.ids[s], got.ids[s]);
        try std.testing.expectEqual(sent.ups[s], got.ups[s]);
        try std.testing.expectEqual(sent.cancels[s], got.cancels[s]);
        try std.testing.expectEqual(sent.moved[s], got.moved[s]);
        if (sent.moved[s]) try std.testing.expectEqual(sent.last_x[s] - sent.start_x[s], got.last_x[s] - got.start_x[s]);
    }
}

extern "user32" fn GetSystemMetrics(i32) callconv(.winapi) i32;

const TouchRig = struct { rig: Rig, inj: touch_inject.Injector };

/// Whether this run is `test-windows-input`'s (`WGZ_INPUT_TESTS=1`). Injected touch goes through the desktop's real input stack,
/// so it needs the test window uncovered and nobody using the machine; the other legs skip those tests at once.
fn injectedInputRun() bool {
    const v = std.c.getenv("WGZ_INPUT_TESTS") orelse return false;
    return std.mem.eql(u8, std.mem.span(v), "1");
}

/// A rig plus an injector for `n` simultaneous contacts. Skips outside `test-windows-input` (`injectedInputRun`), and (with the
/// evidence printed) when this machine's input stack does not deliver `n` injected contacts as continuous drags (a down, a move
/// and an up each, under stable ids).
fn touchRig(n: u32) !TouchRig {
    if (!injectedInputRun()) return error.SkipZigTest;
    var rig = try Rig.initVisible(900, 500);
    errdefer rig.deinit();
    var inj = touch_inject.Injector.create(n) catch |e| {
        std.debug.print("touch device for {d} contacts failed: {s} {s} GetLastError={d}\n", .{ n, @errorName(e), touch_inject.last_failure.call, touch_inject.last_failure.code });
        return e;
    };
    errdefer inj.destroy();
    // Probe: n contacts down, one update, all up must come back as n contacts with stable ids (a down, a move and an up each).
    try report(&rig, &inj, n, .down, 0);
    try report(&rig, &inj, n, .update, 1);
    try report(&rig, &inj, n, .up, 1);
    var probe: TouchTally = .{};
    try probe.drain(&rig);
    if (probe.n != n or probe.downsSeen() != n or probe.moves == 0) {
        std.debug.print("skipping: {d} injected contacts (down, one update, up) came back as {d} distinct pointer ids with {d} downs and {d} moves (SM_DIGITIZER={d}, SM_MAXIMUMTOUCHES={d}); the injection calls returned success\n", .{ n, probe.n, probe.downsSeen(), probe.moves, GetSystemMetrics(94), GetSystemMetrics(95) });
        return error.SkipZigTest;
    }
    return .{ .rig = rig, .inj = inj };
}

fn multiTouchDrained(n: u32) !void {
    var t = try touchRig(n);
    defer t.rig.deinit();
    defer t.inj.destroy();
    recordSent(&t.rig);
    defer stopRecording(&t.rig);
    var tally: TouchTally = .{};
    try report(&t.rig, &t.inj, n, .down, 0);
    try tally.drain(&t.rig);
    for (1..4) |k| {
        try report(&t.rig, &t.inj, n, .update, @intCast(k));
        try tally.drain(&t.rig);
    }
    try report(&t.rig, &t.inj, n, .up, 4);
    try tally.drain(&t.rig);
    try expectAsSent(&tally, n);
    try std.testing.expect(tally.moves >= n);
    try std.testing.expectEqual(@as(u64, 0), t.rig.child.input.dropped());
    try std.testing.expectEqual(@as(u64, 0), t.rig.child.input.lostTransitions());
}

/// Each undrained update moves its contacts by `k % sweep` px from the start, so a long run stays inside the window.
const sweep = 37;

fn multiTouchUndrained(n: u32) !void {
    var t = try touchRig(n);
    defer t.rig.deinit();
    defer t.inj.destroy();
    recordSent(&t.rig);
    defer stopRecording(&t.rig);
    var tally: TouchTally = .{};
    try report(&t.rig, &t.inj, n, .down, 0);
    // Enough update reports of n moves to overflow the 1024-event queue that nobody drains (for 80 contacts: 20 x 80 = 1600).
    const reports: u32 = @max(20, 1600 / n);
    for (1..reports + 1) |k| try report(&t.rig, &t.inj, n, .update, @intCast(k % sweep));
    try report(&t.rig, &t.inj, n, .up, @intCast(reports % sweep));
    try tally.drain(&t.rig);
    // Each contact's latest move survived too: without a lift by Windows, the final update, `reports % sweep` px from its start.
    try expectAsSent(&tally, n);
    try std.testing.expectEqual(@as(u64, 0), t.rig.child.input.lostTransitions());
}

test "injected touch: multi-touch: 2 injected contacts each get a down and an up with a stable distinct id, none dropped" {
    try multiTouchDrained(2);
}

test "injected touch: multi-touch: 80 injected contacts each get a down and an up with a stable distinct id, none dropped" {
    try multiTouchDrained(80);
}

/// What `fakePointerInfo` reports for every pointer id: the test sets it before each synthesized `WM_POINTER*` message.
var fake_pointer: win32.POINTER_INFO = std.mem.zeroes(win32.POINTER_INFO);

fn fakePointerInfo(id: u32, pi: *win32.POINTER_INFO) callconv(.winapi) i32 {
    pi.* = fake_pointer;
    pi.pointerId = id;
    return 1;
}

extern "user32" fn GetCapture() callconv(.winapi) ?win32.HWND;

/// A hidden rig whose pointer messages come from `fakePointerInfo`.
fn initFakePointer() !Rig {
    var rig = try Rig.initOpts(false);
    rig.child.pointer_source = fakePointerInfo;
    return rig;
}

extern "user32" fn GetWindowLongPtrW(win32.HWND, i32) callconv(.winapi) isize;

/// Sends `msg` for pointer 7 of `kind` (a POINTER_INPUT_TYPE) with `flags`, as `GetPointerInfo` would describe it.
fn sendPointer(rig: *Rig, msg: u32, kind: u32, flags: u32, change: u32) void {
    fake_pointer = std.mem.zeroes(win32.POINTER_INFO);
    fake_pointer.pointerType = kind;
    fake_pointer.pointerFlags = flags;
    fake_pointer.ButtonChangeType = change;
    // Straight to the window procedure: `SendMessage` of a `WM_POINTER*` is refused by Windows (error 87) in a process that has run
    // other tests first (measured on the wgpu_native leg, whose tests share one process; the port runs each in its own), and
    // `fake_pointer` stands in for the pointer the system would have to know.
    const proc: WNDPROC = @ptrFromInt(@as(usize, @bitCast(GetWindowLongPtrW(rig.child.hwnd, GWLP_WNDPROC))));
    _ = CallWindowProcW(proc, rig.child.hwnd, msg, 7, 0);
}

fn popPointer(rig: *Rig) !input.PointerEvent {
    const ev = rig.child.input.pop() orelse return error.NoEvent;
    return switch (ev) {
        .pointer => |p| p,
        else => error.NotAPointerEvent,
    };
}

// Synthesized, not injected: measured 2026-12-08, `InjectSyntheticPointerInput` delivers an up injected with POINTER_FLAG_CANCELED
// (with or without in-range and in-contact, and an update with it too) without the flag, so only the system's own cancel has it.
test "pointer: an up with POINTER_FLAG_CANCELED is cancel, out of contact, and the system's leave follows it" {
    var rig = try initFakePointer();
    defer rig.deinit();
    const pf = input.pf;
    const touch = 2;
    sendPointer(&rig, input.wm.pointerenter, touch, 0x2, 0);
    sendPointer(&rig, input.wm.pointerdown, touch, 0x2 | pf.incontact | pf.first, 1);
    sendPointer(&rig, input.wm.pointerup, touch, pf.canceled, 2);
    sendPointer(&rig, input.wm.pointerleave, touch, 0, 0);
    try std.testing.expectEqual(input.PointerPhase.enter, (try popPointer(&rig)).phase);
    try std.testing.expectEqual(input.PointerPhase.down, (try popPointer(&rig)).phase);
    const c = try popPointer(&rig);
    try std.testing.expectEqual(input.PointerPhase.cancel, c.phase);
    try std.testing.expectEqual(input.PointerKind.touch, c.kind);
    try std.testing.expectEqual(@as(u32, 7), c.id);
    try std.testing.expect(!c.in_contact and !c.buttons.any());
    try std.testing.expectEqual(@as(f32, 0), c.pressure);
    try std.testing.expectEqual(input.PointerPhase.leave, (try popPointer(&rig)).phase);
    try std.testing.expect(rig.child.input.pop() == null);

    // A plain up is still up.
    sendPointer(&rig, input.wm.pointerdown, touch, 0x2 | pf.incontact | pf.first, 1);
    sendPointer(&rig, input.wm.pointerup, touch, 0, 2);
    try std.testing.expectEqual(input.PointerPhase.down, (try popPointer(&rig)).phase);
    try std.testing.expectEqual(input.PointerPhase.up, (try popPointer(&rig)).phase);
}

test "pointer: a cancelled mouse up releases the capture its down took" {
    var rig = try initFakePointer();
    defer rig.deinit();
    const mouse = 4;
    sendPointer(&rig, input.wm.pointerdown, mouse, 0x2 | input.pf.incontact | input.pf.first, 1);
    try std.testing.expectEqual(@as(?win32.HWND, rig.child.hwnd), GetCapture());
    sendPointer(&rig, input.wm.pointerup, mouse, input.pf.canceled, 2);
    try std.testing.expectEqual(@as(?win32.HWND, null), GetCapture());
    try std.testing.expectEqual(input.PointerPhase.down, (try popPointer(&rig)).phase);
    try std.testing.expectEqual(input.PointerPhase.cancel, (try popPointer(&rig)).phase);
}

test "injected touch: multi-touch: 2 contacts never drained across many reports still lose no down or up" {
    try multiTouchUndrained(2);
}

test "injected touch: multi-touch: 80 contacts never drained across more reports than the queue holds still lose no down or up" {
    try multiTouchUndrained(80);
}

// ---------------------------------------------------------------- preedit

const WM_IME_COMPOSITION = input.wm.ime_composition;
const WM_IME_ENDCOMPOSITION = input.wm.ime_endcomposition;
const WM_IME_SETCONTEXT = input.wm.ime_setcontext;
const FakeIme = win32.testing.FakeIme;
/// Every preedit test runs once per way `DefWindowProc` may deliver a result's `WM_CHAR`s.
const result_modes = [_]FakeIme.ResultMode{ .sent, .posted };

/// A host and a keyboard child with `preedit` (or without), with `ime` attached to it, the child believing it has the keyboard
/// focus (the test windows are hidden, so Windows grants none).
fn initPreedit(ime: *FakeIme, mode: FakeIme.ResultMode, preedit: bool) !Rig {
    return initIme(ime, .{ .result = mode }, preedit, true);
}

/// `initPreedit` with the fake's options, and the focus only when `focused`.
fn initIme(ime: *FakeIme, opts: FakeIme.Options, preedit: bool, focused: bool) !Rig {
    const alloc = std.testing.allocator;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz preedit test"), 200, 120, false);
    errdefer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 200, .height = 120, .keyboard = true, .preedit = preedit });
    host.attach(child);
    ime.attach(child, opts);
    var r: Rig = .{ .host = host, .child = child };
    if (focused) r.send(WM_SETFOCUS, 0, 0);
    r.drain();
    return r;
}

/// Ends a preedit test: the fake comes off before the window goes.
fn deinitPreedit(rig: *Rig, ime: *FakeIme) void {
    ime.detach();
    rig.deinit();
}

fn popPreedit(rig: *Rig) !input.Preedit {
    const ev = rig.child.input.pop() orelse return error.NoEvent;
    return switch (ev) {
        .preedit => |p| p,
        else => error.NotAPreeditEvent,
    };
}

/// Text input on, applied, and nothing queued.
fn textOn(rig: *Rig, caret: input.Rect) void {
    rig.child.setTextInput(true, caret);
    rig.drain();
}

test "preedit: composition updates arrive as preedit, then an empty one and the commit" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{ .x = 10, .y = 20, .width = 2, .height = 16 });

        try std.testing.expect(ime.compose("に", 3, null));
        const a = try popPreedit(&rig);
        try std.testing.expectEqualStrings("に", a.text());
        try std.testing.expectEqual(input.PreeditRange{ .start = 3, .end = 3 }, a.cursor.?);
        try std.testing.expect(ime.composing());
        try std.testing.expect(ime.compose("にほ", 3, null)); // caret between
        const b = try popPreedit(&rig);
        try std.testing.expectEqualStrings("にほ", b.text());
        try std.testing.expectEqual(input.PreeditRange{ .start = 3, .end = 3 }, b.cursor.?);

        try std.testing.expect(ime.commit("日本", null));
        _ = rig.host.pump(); // posted WM_CHARs
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try std.testing.expectEqual(@as(u21, 0x65E5), try rig.popText());
        try std.testing.expectEqual(@as(u21, 0x672C), try rig.popText());
        try rig.expectEmpty();
        try std.testing.expect(!ime.composing());
    }
}

test "preedit: a cancelled composition ends with one empty preedit and no text" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});

        try std.testing.expect(ime.compose("に", 3, null));
        _ = try popPreedit(&rig);
        ime.cancel(); // the user's Escape: an empty composition, then the end
        _ = rig.host.pump();
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try rig.expectEmpty(); // cleared once, and no text
        try std.testing.expect(!ime.composing());
        try std.testing.expectEqual(@as(u32, 0), ime.cancels()); // the user's cancel, not the window's

        try std.testing.expect(ime.compose("に", 3, null));
        _ = try popPreedit(&rig);
        rig.send(WM_IME_ENDCOMPOSITION, 0, 0); // ended without a composition message
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try rig.expectEmpty();
    }
}

test "preedit: the clause being converted is the cursor range" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.compose("日本に", 6, .{ .start = 0, .end = 6 }));
        const p = try popPreedit(&rig);
        try std.testing.expectEqualStrings("日本に", p.text());
        try std.testing.expectEqual(input.PreeditRange{ .start = 0, .end = 6 }, p.cursor.?);
    }
}

test "preedit: a commit that continues gives the empty preedit, the commit's text, then the new composition" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.compose("日に", 6, null));
        _ = try popPreedit(&rig);

        // The Korean shape: a result and the rest of the composition in one message. Whether the WM_CHAR is sent from inside
        // DefWindowProc or posted ahead of the message, the new composition comes after the text.
        try std.testing.expect(ime.commit("日", "に"));
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u21, 0x65E5), try rig.popText());
        const rest = try popPreedit(&rig);
        try std.testing.expectEqualStrings("に", rest.text());
        try rig.expectEmpty();
        try std.testing.expect(ime.composing());
    }
}

test "preedit: a commit beyond the BMP is two WM_CHAR units and one text" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.commit("\u{1F600}", null));
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u21, 0x1F600), try rig.popText());
        try rig.expectEmpty();
        try std.testing.expectEqual(@as(u32, 2), ime.charsDelivered());
    }
}

test "preedit: nothing while text input is off, turning it off clears the composition, and losing focus commits it" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        try std.testing.expect(!ime.attached()); // text input starts off, so the IME is detached
        try std.testing.expect(!ime.compose("に", 3, null));
        try rig.expectEmpty();

        textOn(&rig, .{});
        try std.testing.expect(ime.compose("に", 3, null));
        _ = try popPreedit(&rig);
        rig.child.setTextInput(false, .{});
        rig.drain(); // applies on the window thread; drain discards, so look at the effect below
        try std.testing.expect(!ime.compose("に", 3, null));
        try rig.expectEmpty();

        rig.child.setTextInput(true, .{});
        _ = rig.host.pump();
        try std.testing.expect(ime.compose("に", 3, null));
        _ = try popPreedit(&rig);
        rig.send(WM_KILLFOCUS, 0, 0);
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try std.testing.expectEqual(@as(u21, 0x306B), try rig.popText()); // focus loss keeps the composition
        try std.testing.expect(!(try rig.popFocus()));
    }
}

test "preedit: setTextInput(false) mid-composition delivers the clearing preedit" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        rig.child.setTextInput(true, .{});
        _ = rig.host.pump();
        try std.testing.expect(ime.compose("に", 3, null));
        _ = rig.child.input.pop();
        rig.child.setTextInput(false, .{});
        _ = rig.host.pump();
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
    }
}

test "preedit: setTextInput attaches and detaches the IME and places both of its windows at the caret" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{ .x = 10, .y = 20, .width = 2, .height = 16 });
        try std.testing.expect(ime.attached());
        const comp = ime.compositionForm().?;
        try std.testing.expectEqual(@as(i32, 10), comp.ptCurrentPos.x);
        try std.testing.expectEqual(@as(i32, 20), comp.ptCurrentPos.y);
        const cand = ime.candidateForm().?;
        try std.testing.expectEqual(win32.RECT{ .left = 10, .top = 20, .right = 12, .bottom = 36 }, cand.rcArea);
        try std.testing.expectEqual(@as(i32, 36), cand.ptCurrentPos.y);
        rig.child.setTextInput(false, .{});
        rig.drain();
        try std.testing.expect(!ime.attached());
        try std.testing.expect(!ime.compose("に", 3, null));
    }
}

test "preedit: the IME's composition window is suppressed with the option, and shown without it" {
    for ([_]bool{ true, false }) |preedit| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, .sent, preedit);
        defer deinitPreedit(&rig, &ime);
        rig.send(WM_IME_SETCONTEXT, 1, @bitCast(@as(usize, input.gcs.isc_showuicompositionwindow | 0xF)));
        try std.testing.expectEqual(!preedit, ime.compositionWindowShown());
    }
}

test "preedit: a composition longer than the window reads is clipped, the preedit to its bytes and the focus-loss commit to max_units" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        const n = win32.Composition.max_units + 44;
        const long: [3 * n]u8 = @bitCast(@as([n][3]u8, @splat("あ".*)));
        try std.testing.expect(ime.compose(&long, long.len, null));
        const p = try popPreedit(&rig);
        try std.testing.expect(p.text().len <= input.max_preedit_bytes);
        try std.testing.expect(p.text().len >= input.max_preedit_bytes - 3);
        try std.testing.expect(std.mem.startsWith(u8, &long, p.text()));
        rig.send(WM_KILLFOCUS, 0, 0);
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        for (0..win32.Composition.max_units) |_| try std.testing.expectEqual(@as(u21, 0x3042), try rig.popText());
        try std.testing.expect(!(try rig.popFocus()));
    }
}

test "preedit: with the option off (the default) composition messages produce nothing, and a commit is text" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, false);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.compose("に", 3, null));
        rig.send(WM_IME_ENDCOMPOSITION, 0, 0);
        try rig.expectEmpty();
        try std.testing.expect(ime.commit("日", null));
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u21, 0x65E5), try rig.popText());
        try rig.expectEmpty();
    }
}

test "preedit: driving the fake from another thread delivers the same events" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        const Driver = struct {
            fn run(f: *FakeIme, done: *std.atomic.Value(bool)) void {
                _ = f.compose("に", 3, null);
                _ = f.commit("日", "ほ");
                done.store(true, .release);
            }
        };
        var done: std.atomic.Value(bool) = .init(false);
        const t = try std.Thread.spawn(.{}, Driver.run, .{ &ime, &done });
        // Messages sent from another thread are handled while this one pumps.
        while (!done.load(.acquire)) {
            _ = rig.host.pump();
            std.Thread.yield() catch {};
        }
        t.join();
        _ = rig.host.pump();
        try std.testing.expectEqualStrings("に", (try popPreedit(&rig)).text());
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try std.testing.expectEqual(@as(u21, 0x65E5), try rig.popText());
        try std.testing.expectEqualStrings("ほ", (try popPreedit(&rig)).text());
        try rig.expectEmpty();
    }
}

test "preedit: the option needs keyboard" {
    const alloc = std.testing.allocator;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz preedit test"), 200, 120, false);
    defer host.destroy();
    const child = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 200, .height = 120, .preedit = true });
    defer child.destroy();
    try std.testing.expect(!child.preedit);
}

// ---------------------------------------------------------------- cancelling the composition

test "cancel: cancelComposition mid-composition cancels the IME once, keeps it attached, and gives one empty preedit and no text" {
    for (result_modes) |mode| for ([_]bool{ false, true }) |cancel_commits| {
        var ime: FakeIme = .{};
        var rig = try initIme(&ime, .{ .result = mode, .cancel_commits = cancel_commits }, true, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.compose("한", 3, null));
        _ = try popPreedit(&rig);
        rig.child.cancelComposition();
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u32, 1), ime.cancels());
        try std.testing.expect(ime.attached());
        try std.testing.expect(!ime.composing());
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try rig.expectEmpty();
        // An IME that commits what it is told to cancel has its result dropped: no WM_CHAR reaches the window.
        try std.testing.expectEqual(@as(u32, @intFromBool(cancel_commits)), ime.results());
        try std.testing.expectEqual(@as(u32, 0), ime.charsDelivered());
        // Text input is still on: the next composition is delivered.
        try std.testing.expect(ime.compose("に", 3, null));
        try std.testing.expectEqualStrings("に", (try popPreedit(&rig)).text());
    };
}

test "cancel: setTextInput(false) cancels the composition before it detaches the IME" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        try std.testing.expect(ime.compose("한", 3, null));
        _ = try popPreedit(&rig);
        rig.child.setTextInput(false, .{});
        _ = rig.host.pump();
        // A cancel after the detach would find no context to notify.
        try std.testing.expectEqual(@as(u32, 1), ime.cancels());
        try std.testing.expect(!ime.attached());
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try rig.expectEmpty();
    }
}

test "cancel: focus loss mid-composition on a preedit window commits the last preedit, cancels the IME, then releases keys" {
    for (result_modes) |mode| for ([_]bool{ false, true }) |cancel_commits| {
        var ime: FakeIme = .{};
        var rig = try initIme(&ime, .{ .result = mode, .cancel_commits = cancel_commits }, true, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        rig.send(WM_KEYDOWN, 0x10, keyLParam(0x2A, false, false, false)); // left Shift, held when the focus goes
        _ = try rig.popKey();
        try std.testing.expect(ime.compose("한", 3, null));
        _ = try popPreedit(&rig);
        rig.send(WM_KILLFOCUS, 0, 0);
        _ = rig.host.pump();
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        try std.testing.expectEqual(@as(u21, 0xD55C), try rig.popText());
        const up = try rig.popKey();
        try std.testing.expect(up.phase == .up and up.key == .shift_left);
        try std.testing.expect(!(try rig.popFocus()));
        try rig.expectEmpty();
        try std.testing.expectEqual(@as(u32, 1), ime.cancels());
        // An IME that commits on the cancel has its result dropped, so the composition is not typed a second time.
        try std.testing.expectEqual(@as(u32, @intFromBool(cancel_commits)), ime.results());
        try std.testing.expectEqual(@as(u32, 0), ime.charsDelivered());
    };
}

test "cancel: focus loss commits the IME's whole composition, not the preedit's clipped copy" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        const n = 300; // past the preedit's bytes and the 256 units the window once read
        const long: [3 * n]u8 = @bitCast(@as([n][3]u8, @splat("あ".*)));
        try std.testing.expect(ime.compose(&long, long.len, null));
        try std.testing.expect((try popPreedit(&rig)).text().len < long.len);
        rig.send(WM_KILLFOCUS, 0, 0);
        try std.testing.expect((try popPreedit(&rig)).isEmpty());
        for (0..n) |_| try std.testing.expectEqual(@as(u21, 0x3042), try rig.popText());
        try std.testing.expect(!(try rig.popFocus()));
        try rig.expectEmpty();
    }
}

test "cancel: a composition that arrives after the focus left is cancelled, not shown" {
    for (result_modes) |mode| {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, mode, true);
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        // A commit that goes on composing posts the new composition; the focus leaves before it is handled.
        try std.testing.expect(ime.commit("日", "に"));
        rig.send(WM_KILLFOCUS, 0, 0);
        _ = rig.host.pump();
        var focus_lost = false;
        while (rig.child.input.pop()) |ev| switch (ev) {
            .focus => |f| focus_lost = focus_lost or !f,
            .preedit => |p| try std.testing.expect(!focus_lost or p.isEmpty()),
            else => {},
        };
        try std.testing.expect(focus_lost);
        try std.testing.expectEqual(@as(u32, 1), ime.cancels());
        try std.testing.expect(!ime.composing());
        // And one sent while the window has no focus.
        try std.testing.expect(ime.compose("ほ", 3, null));
        _ = rig.host.pump();
        try rig.expectEmpty();
        try std.testing.expectEqual(@as(u32, 2), ime.cancels());
        try std.testing.expect(!ime.composing());
    }
}

test "cancel: focus loss leaves the composition to the IME without the preedit option, and cancels nothing with none showing" {
    for (result_modes) |mode| {
        {
            var ime: FakeIme = .{};
            var rig = try initPreedit(&ime, mode, false);
            defer deinitPreedit(&rig, &ime);
            textOn(&rig, .{});
            try std.testing.expect(ime.compose("한", 3, null));
            rig.send(WM_KILLFOCUS, 0, 0);
            try std.testing.expect(!(try rig.popFocus()));
            try rig.expectEmpty();
            try std.testing.expectEqual(@as(u32, 0), ime.cancels());
        }
        {
            var ime: FakeIme = .{};
            var rig = try initPreedit(&ime, mode, true);
            defer deinitPreedit(&rig, &ime);
            textOn(&rig, .{});
            rig.send(WM_KILLFOCUS, 0, 0);
            try std.testing.expect(!(try rig.popFocus()));
            try rig.expectEmpty();
            try std.testing.expectEqual(@as(u32, 0), ime.cancels());
        }
    }
}

test "cancel: from another thread it is applied through the posted message, and two calls before a pump cancel once" {
    var ime: FakeIme = .{};
    var rig = try initPreedit(&ime, .sent, true);
    defer deinitPreedit(&rig, &ime);
    textOn(&rig, .{});
    try std.testing.expect(ime.compose("한", 3, null));
    _ = try popPreedit(&rig);
    const Canceller = struct {
        fn run(c: *win32.ChildWindow) void {
            c.cancelComposition();
            c.cancelComposition();
        }
    };
    const t = try std.Thread.spawn(.{}, Canceller.run, .{rig.child});
    t.join();
    try std.testing.expectEqual(@as(u32, 0), ime.cancels()); // nothing until the window thread pumps
    _ = rig.host.pump();
    try std.testing.expectEqual(@as(u32, 1), ime.cancels());
    try std.testing.expect((try popPreedit(&rig)).isEmpty());
    try rig.expectEmpty();
}

test "cancel: nothing without keyboard, with text input off, or without the focus" {
    {
        var rig = try Rig.initOpts(false);
        defer rig.deinit();
        rig.child.cancelComposition();
        _ = rig.host.pump();
        try rig.expectEmpty();
    }
    {
        var ime: FakeIme = .{};
        var rig = try initPreedit(&ime, .sent, true);
        defer deinitPreedit(&rig, &ime);
        rig.child.cancelComposition();
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u32, 0), ime.cancels());
        // Turned on later, the cancel made while it was off is not applied.
        textOn(&rig, .{});
        try std.testing.expectEqual(@as(u32, 0), ime.cancels());
    }
    {
        var ime: FakeIme = .{};
        var rig = try initIme(&ime, .{}, true, false); // never focused
        defer deinitPreedit(&rig, &ime);
        textOn(&rig, .{});
        rig.child.cancelComposition();
        _ = rig.host.pump();
        try std.testing.expectEqual(@as(u32, 0), ime.cancels());
    }
}

const WM_CLOSE = 0x0010;
const WM_APP = 0x8000;

test "close: a close request is delivered and ignored, and the window survives" {
    var rig = try Rig.init();
    defer rig.deinit();
    try std.testing.expect(!rig.host.takeCloseRequest());
    _ = SendMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(rig.host.pump());
    try std.testing.expect(IsWindow(rig.host.hwnd) != 0);
    try std.testing.expect(rig.host.takeCloseRequest());
    try std.testing.expect(!rig.host.takeCloseRequest());
    // Still a working window: a posted close is the same, and two before one take are one request.
    _ = PostMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    _ = PostMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(rig.host.pump());
    try std.testing.expect(IsWindow(rig.host.hwnd) != 0);
    try std.testing.expect(rig.host.takeCloseRequest());
    try std.testing.expect(!rig.host.takeCloseRequest());
    try std.testing.expect(rig.host.pump());
    try std.testing.expect(IsWindow(rig.child.hwnd) != 0);
}

test "close: accepting a close request destroys the window and pump goes false" {
    var rig = try Rig.init();
    defer rig.deinit();
    _ = SendMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(rig.host.pump());
    try std.testing.expect(rig.host.takeCloseRequest());
    const hwnd = rig.host.hwnd;
    rig.host.close();
    try std.testing.expect(IsWindow(hwnd) == 0);
    try std.testing.expect(!rig.host.pump());
    try std.testing.expect(!rig.host.pump());
    rig.host.close(); // closing twice is harmless
}

test "close: the request is also an event in the child's queue, after the input before it, and wakes the waker" {
    var rig = try Rig.init();
    defer rig.deinit();
    var waker: sync.Waker = .{};
    rig.child.input.setWaker(&waker);
    rig.send(WM_KEYDOWN, 0x41, keyLParam(0x1E, false, false, false));
    _ = waker.waitMs(0); // consume the key's wake
    _ = SendMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(waker.waitMs(0));
    try std.testing.expectEqual(input.Key.a, (try rig.popKey()).key);
    try std.testing.expect((rig.child.input.pop() orelse return error.NoEvent) == .close_request);
    try rig.expectEmpty();
    // The window-thread flag and the window itself are as before.
    try std.testing.expect(rig.host.takeCloseRequest());
    try std.testing.expect(IsWindow(rig.host.hwnd) != 0);
    // Each request is one event, even when the flag has not been taken.
    _ = SendMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    _ = SendMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect((rig.child.input.pop() orelse return error.NoEvent) == .close_request);
    try std.testing.expect((rig.child.input.pop() orelse return error.NoEvent) == .close_request);
    try rig.expectEmpty();
}

test "close: with no child attached only the flag is set, and a later child gets the request, not the one it replaced" {
    const alloc = std.testing.allocator;
    const host = try win32.HostWindow.create(alloc, std.unicode.utf8ToUtf16LeStringLiteral("wgz close test"), 200, 120, false);
    defer host.destroy();
    _ = SendMessageW(host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(host.takeCloseRequest());
    const first = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 200, .height = 120 });
    defer first.destroy();
    host.attach(first);
    const second = try win32.ChildWindow.create(alloc, host.hwnd, .{ .width = 200, .height = 120 });
    defer second.destroy();
    host.attach(second);
    while (first.input.pop()) |_| {}
    while (second.input.pop()) |_| {}
    _ = SendMessageW(host.hwnd, WM_CLOSE, 0, 0);
    try std.testing.expect(first.input.pop() == null);
    try std.testing.expect((second.input.pop() orelse return error.NoEvent) == .close_request);
}

const Waker = struct {
    host: *win32.HostWindow,
    kind: enum { wake, post },
    woke_at: std.atomic.Value(i64) = .init(0),

    fn run(self: *Waker) void {
        sync.sleepMs(40);
        self.woke_at.store(@intCast(sync.nowNs()), .release);
        switch (self.kind) {
            .wake => self.host.wake(),
            .post => _ = PostMessageW(self.host.hwnd, WM_APP + 7, 0, 0),
        }
    }
};

test "wait: wake from another thread ends a long wait promptly" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.drain();
    var w: Waker = .{ .host = rig.host, .kind = .wake };
    const t = try std.Thread.spawn(.{}, Waker.run, .{&w});
    rig.host.wait(10_000);
    const end: i64 = @intCast(sync.nowNs());
    t.join();
    const woke = w.woke_at.load(.acquire);
    try std.testing.expect(woke != 0);
    try std.testing.expect(end - woke < 5000 * std.time.ns_per_ms); // woken, not slept the 10 s: loose enough for a loaded machine
}

test "wait: a message ends it, a wake before it is not lost, a timeout returns" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.drain();
    // A message posted from another thread ends the wait.
    var w: Waker = .{ .host = rig.host, .kind = .post };
    const t = try std.Thread.spawn(.{}, Waker.run, .{&w});
    rig.host.wait(10_000);
    const end: i64 = @intCast(sync.nowNs());
    t.join();
    try std.testing.expect(end - w.woke_at.load(.acquire) < 5000 * std.time.ns_per_ms);
    // A message already queued (waited on, not pumped) ends a wait at once.
    var start = sync.nowNs();
    rig.host.wait(10_000);
    try std.testing.expect(sync.nowNs() - start < 100 * std.time.ns_per_ms);
    try std.testing.expect(rig.host.pump());
    // Two wakes with nobody waiting are one wake: the first wait returns, the next really waits.
    rig.host.wake();
    rig.host.wake();
    start = sync.nowNs();
    rig.host.wait(10_000);
    try std.testing.expect(sync.nowNs() - start < 1000 * std.time.ns_per_ms);
    start = sync.nowNs();
    rig.host.wait(60);
    try std.testing.expect(sync.nowNs() - start >= 50 * std.time.ns_per_ms);
}

test "wait: a close request ends it" {
    var rig = try Rig.init();
    defer rig.deinit();
    rig.drain();
    _ = PostMessageW(rig.host.hwnd, WM_CLOSE, 0, 0);
    const start = sync.nowNs();
    rig.host.wait(10_000);
    try std.testing.expect(sync.nowNs() - start < 1000 * std.time.ns_per_ms);
    try std.testing.expect(rig.host.pump());
    try std.testing.expect(rig.host.takeCloseRequest());
}

test "wait: the queue-status mask is Windows 8's QS_ALLINPUT, with touch and pointer input" {
    try std.testing.expectEqual(@as(u32, 0x1CFF), win32.wait_input_mask);
}

const TouchWaker = struct {
    inj: *touch_inject.Injector,
    contact: touch_inject.Contact,
    sent_at: std.atomic.Value(i64) = .init(0),

    fn run(self: *TouchWaker) void {
        sync.sleepMs(40);
        self.sent_at.store(@intCast(sync.nowNs()), .release);
        self.inj.frame(&.{self.contact}) catch {};
    }
};

test "injected touch: wait: injected touch (WM_POINTER) ends a long wait" {
    var t = try touchRig(1);
    defer t.rig.deinit();
    defer t.inj.destroy();
    t.rig.drain();
    var c = contactAt(&t.rig, 0, 0);
    c.phase = .down;
    if (WindowFromPoint(.{ .x = c.x, .y = c.y }) != t.rig.child.hwnd) {
        std.debug.print("skipping: another window covers the test window, so injected touch would not reach it\n", .{});
        return error.SkipZigTest;
    }
    var w: TouchWaker = .{ .inj = &t.inj, .contact = c };
    const th = try std.Thread.spawn(.{}, TouchWaker.run, .{&w});
    t.rig.host.wait(10_000);
    const end: i64 = @intCast(sync.nowNs());
    th.join();
    // Woken by the touch, not by the timeout. Measured 2026-12-03: injected touch ends the wait even with the pre-Windows 8 mask
    // (0x04FF) or a keys-only mask, so this proves touch wakes a wait but not that QS_TOUCH and QS_POINTER are needed; the mask
    // test above pins those bits to winuser.h's Windows 8 QS_ALLINPUT.
    try std.testing.expect(end - w.sent_at.load(.acquire) < 5000 * std.time.ns_per_ms);
    try std.testing.expect(t.rig.host.pump());
    try report(&t.rig, &t.inj, 1, .up, 0); // lift it
}

extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(.winapi) i32;

const WM_SETTINGCHANGE = 0x001A;
const WM_DISPLAYCHANGE = 0x007E;
const SPI_GETWHEELSCROLLLINES = 0x0068;
const SPI_GETWHEELSCROLLCHARS = 0x006C;

var fake_system: win32.System = .{ .refresh_ns = 16_666_667, .lines = 3, .chars = 3 };
var fake_reads: u32 = 0;

fn fakeSystem(_: win32.HWND) win32.System {
    fake_reads += 1;
    return fake_system;
}

/// The wheel delta in the high word of wParam; the low word (key state) is 0.
fn wheelW(delta: i16) usize {
    return @as(usize, @as(u16, @bitCast(delta))) << 16;
}

fn popMetrics(rig: *Rig) !input.Metrics {
    while (rig.child.input.pop()) |ev| switch (ev) {
        .metrics => |m| return m,
        else => {},
    };
    return error.NoMetrics;
}

test "wheel: a whole notch is unit notch, a fractional delta (precision touchpad) is smooth, both in notches" {
    var rig = try Rig.init();
    defer rig.deinit();
    const Case = struct { msg: u32, delta: i16, x: f32, y: f32, unit: input.WheelUnit };
    const cases = [_]Case{
        .{ .msg = input.wm.mousewheel, .delta = 120, .x = 0, .y = 1, .unit = .notch },
        .{ .msg = input.wm.mousewheel, .delta = -240, .x = 0, .y = -2, .unit = .notch },
        .{ .msg = input.wm.mousewheel, .delta = 30, .x = 0, .y = 0.25, .unit = .smooth },
        .{ .msg = input.wm.mousehwheel, .delta = 120, .x = 1, .y = 0, .unit = .notch },
        .{ .msg = input.wm.mousehwheel, .delta = -60, .x = -0.5, .y = 0, .unit = .smooth },
    };
    for (cases) |c| {
        rig.send(c.msg, wheelW(c.delta), 0);
        const ev = rig.child.input.pop() orelse return error.NoEvent;
        const p = ev.pointer;
        try std.testing.expectEqual(input.PointerPhase.wheel, p.phase);
        try std.testing.expectEqual(c.x, p.wheel_x);
        try std.testing.expectEqual(c.y, p.wheel_y);
        try std.testing.expectEqual(c.unit, p.wheel_unit);
    }
}

test "metrics: the system's wheel lines and chars and the monitor's refresh interval are read at create" {
    var rig = try Rig.init();
    defer rig.deinit();
    var lines: u32 = 0;
    var chars: u32 = 0;
    _ = SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
    _ = SystemParametersInfoW(SPI_GETWHEELSCROLLCHARS, 0, &chars, 0);
    const m = rig.child.metrics();
    try std.testing.expectEqual(lines, m.lines_per_notch);
    try std.testing.expectEqual(chars, m.chars_per_notch);
    std.debug.print("refresh interval {d} ns ({d:.2} Hz)\n", .{ m.refresh_ns, 1e9 / @as(f64, @floatFromInt(@max(m.refresh_ns, 1))) });
    // A real monitor reports a rate between 24 Hz and 1 kHz.
    try std.testing.expect(m.refresh_ns > 1_000_000 and m.refresh_ns < 41_700_000);
}

const DEVMODEW = extern struct {
    dmDeviceName: [32]u16 = undefined,
    dmSpecVersion: u16 = 0,
    dmDriverVersion: u16 = 0,
    dmSize: u16 = @sizeOf(DEVMODEW),
    dmDriverExtra: u16 = 0,
    dmFields: u32 = 0,
    dmPosition: [2]i32 = undefined,
    dmDisplayOrientation: u32 = 0,
    dmDisplayFixedOutput: u32 = 0,
    dmMisc: [5]i16 = undefined,
    dmFormName: [32]u16 = undefined,
    dmLogPixels: u16 = 0,
    dmBitsPerPel: u32 = 0,
    dmPelsWidth: u32 = 0,
    dmPelsHeight: u32 = 0,
    dmDisplayFlags: u32 = 0,
    dmDisplayFrequency: u32 = 0,
    dmTail: [8]u32 = undefined,
};
extern "user32" fn EnumDisplaySettingsW([*:0]const u16, u32, *DEVMODEW) callconv(.winapi) i32;

test "refresh: every active display's QueryDisplayConfig rate matches EnumDisplaySettings to the hertz, and the window's monitor is one of them" {
    comptime std.debug.assert(@sizeOf(DEVMODEW) == 220);
    var buf: [win32.max_display_paths]input.DisplayPath = undefined;
    const paths = win32.activePaths(&buf);
    try std.testing.expect(paths.len > 0);
    for (paths) |p| {
        var dm: DEVMODEW = .{};
        const ok = EnumDisplaySettingsW(@ptrCast(&p.source_name), 0xFFFFFFFF, &dm) != 0;
        const exact = 1e9 / @as(f64, @floatFromInt(input.refreshNsFromRational(p.rate_num, p.rate_den)));
        std.debug.print("display {f}: QueryDisplayConfig {d}/{d} = {d:.3} Hz, EnumDisplaySettings {d} Hz\n", .{ std.unicode.fmtUtf16Le(std.mem.sliceTo(&p.source_name, 0)), p.rate_num, p.rate_den, exact, if (ok) dm.dmDisplayFrequency else 0 });
        try std.testing.expect(ok);
        try std.testing.expect(@abs(exact - @as(f64, @floatFromInt(dm.dmDisplayFrequency))) < 1.0);
    }
    var rig = try Rig.init();
    defer rig.deinit();
    const s = win32.readSystem(rig.child.hwnd);
    var hit = false;
    for (paths) |p| hit = hit or s.refresh_ns == input.refreshNsFromRational(p.rate_num, p.rate_den);
    try std.testing.expect(hit);
}

test "metrics: WM_SETTINGCHANGE and WM_DISPLAYCHANGE re-read the system and publish only a change" {
    var rig = try Rig.init();
    defer rig.deinit();
    fake_system = .{ .refresh_ns = 16_666_667, .lines = 3, .chars = 3 };
    rig.child.system_source = fakeSystem;
    const w0 = rig.child.metrics().width;
    rig.child.refreshSystem();
    rig.drain();

    // Nothing changed: no event.
    _ = SendMessageW(rig.child.settings_hwnd, WM_SETTINGCHANGE, SPI_GETWHEELSCROLLLINES, 0);
    try rig.expectEmpty();

    fake_system.lines = 7;
    _ = SendMessageW(rig.child.settings_hwnd, WM_SETTINGCHANGE, SPI_GETWHEELSCROLLLINES, 0);
    var m = try popMetrics(&rig);
    try std.testing.expectEqual(@as(u32, 7), m.lines_per_notch);
    try std.testing.expectEqual(w0, m.width);
    try std.testing.expectEqual(@as(u32, 7), rig.child.metrics().lines_per_notch);

    fake_system.refresh_ns = 6_944_444;
    fake_system.chars = input.wheel_page;
    _ = SendMessageW(rig.child.settings_hwnd, WM_DISPLAYCHANGE, 32, 0);
    m = try popMetrics(&rig);
    try std.testing.expectEqual(@as(u32, 6_944_444), m.refresh_ns);
    try std.testing.expectEqual(input.wheel_page, m.chars_per_notch);
    try std.testing.expectEqual(@as(u32, 7), m.lines_per_notch);
}

test "metrics: moving to another monitor re-reads the system before the next pointer event" {
    var rig = try Rig.init();
    defer rig.deinit();
    fake_system = .{ .refresh_ns = 16_666_667, .lines = 3, .chars = 3 };
    rig.child.system_source = fakeSystem;
    rig.child.refreshSystem();
    rig.drain();

    // The window is on the monitor it was on: a wheel notch costs no re-read.
    fake_reads = 0;
    rig.send(input.wm.mousewheel, wheelW(120), 0);
    try std.testing.expectEqual(@as(u32, 0), fake_reads);
    rig.drain();

    // A different monitor handle: the new monitor's rate arrives ahead of the event that noticed it.
    rig.child.monitor = null;
    fake_system.refresh_ns = 8_333_333;
    rig.send(input.wm.mousewheel, wheelW(120), 0);
    const m = try popMetrics(&rig);
    try std.testing.expectEqual(@as(u32, 8_333_333), m.refresh_ns);
    try std.testing.expect(rig.child.input.pop().?.pointer.phase == .wheel);
}

test "metrics: a size change keeps the system values" {
    var rig = try Rig.init();
    defer rig.deinit();
    fake_system = .{ .refresh_ns = 11_111_111, .lines = 5, .chars = 2 };
    rig.child.system_source = fakeSystem;
    rig.child.refreshSystem();
    rig.drain();
    rig.host.resizeClient(260, 150);
    _ = rig.host.pump();
    var saw = false;
    while (rig.child.input.pop()) |ev| switch (ev) {
        .metrics => |m| {
            saw = true;
            try std.testing.expectEqual(@as(u32, 11_111_111), m.refresh_ns);
            try std.testing.expectEqual(@as(u32, 5), m.lines_per_notch);
            try std.testing.expectEqual(@as(u32, 2), m.chars_per_notch);
        },
        else => {},
    };
    try std.testing.expect(saw);
}

/// A display topology the fake display-config calls report; `sized` is what the sizes call says, `actual` what the query finds.
const FakeDisplays = struct {
    var sized: u32 = 0;
    var actual: u32 = 0;
    /// `ERROR_INSUFFICIENT_BUFFER` is returned this many more times whatever the capacity.
    var fail_next: u32 = 0;
    var size_calls: u32 = 0;
    var query_calls: u32 = 0;
    var last_capacity: u32 = 0;
    /// After the first sizes call the topology grows to this many paths (a monitor was plugged in).
    var grow_to: u32 = 0;
    /// The query fails with this code (when nonzero) instead of succeeding.
    var query_error: i32 = 0;
    /// The name lookup fails for this source id (when below 99).
    var nameless: u32 = 99;

    fn reset() void {
        sized = 0;
        actual = 0;
        fail_next = 0;
        size_calls = 0;
        query_calls = 0;
        last_capacity = 0;
        grow_to = 0;
        query_error = 0;
        nameless = 99;
    }

    fn sizes(np: *u32, nm: *u32) i32 {
        size_calls += 1;
        np.* = sized;
        nm.* = sized * 2;
        if (grow_to != 0) actual = grow_to;
        return 0;
    }

    fn query(np: *u32, paths: [*]win32.DISPLAYCONFIG_PATH_INFO, nm: *u32, modes: [*]win32.DISPLAYCONFIG_MODE_INFO) i32 {
        _ = nm;
        _ = modes;
        query_calls += 1;
        last_capacity = np.*;
        if (query_error != 0) return query_error;
        if (fail_next > 0) {
            fail_next -= 1;
            return win32.ERROR_INSUFFICIENT_BUFFER;
        }
        if (np.* < actual) return win32.ERROR_INSUFFICIENT_BUFFER;
        for (0..actual) |i| {
            paths[i] = std.mem.zeroes(win32.DISPLAYCONFIG_PATH_INFO);
            paths[i].source_id = @intCast(i);
            paths[i].rate_num = 60 + @as(u32, @intCast(i));
            paths[i].rate_den = 1;
        }
        np.* = actual;
        return 0;
    }

    fn name(req: *win32.DISPLAYCONFIG_SOURCE_DEVICE_NAME) i32 {
        if (req.id == nameless) return 1;
        req.gdi_name = @splat(0);
        req.gdi_name[0] = 'D';
        req.gdi_name[1] = @intCast('0' + req.id);
        return 0;
    }

    const api: win32.DisplayConfigApi = .{ .sizes = sizes, .query = query, .name = name };
};

test "activePaths: the query is given the buffers' capacity, so a monitor plugged in after the sizes call still fits" {
    FakeDisplays.reset();
    FakeDisplays.sized = 2;
    FakeDisplays.grow_to = 3;
    var buf: [win32.max_display_paths]input.DisplayPath = undefined;
    const paths = win32.activePathsVia(FakeDisplays.api, &buf);
    try std.testing.expectEqual(@as(usize, 3), paths.len);
    try std.testing.expectEqual(@as(u32, win32.max_display_paths), FakeDisplays.last_capacity);
    try std.testing.expectEqual(@as(u32, 1), FakeDisplays.query_calls);
    try std.testing.expectEqual(@as(u32, 62), paths[2].rate_num);
}

test "activePaths: ERROR_INSUFFICIENT_BUFFER asks the sizes again and retries, a bounded number of times" {
    FakeDisplays.reset();
    FakeDisplays.sized = 2;
    FakeDisplays.actual = 2;
    FakeDisplays.fail_next = 2;
    var buf: [win32.max_display_paths]input.DisplayPath = undefined;
    try std.testing.expectEqual(@as(usize, 2), win32.activePathsVia(FakeDisplays.api, &buf).len);
    try std.testing.expectEqual(@as(u32, 3), FakeDisplays.query_calls);
    try std.testing.expectEqual(@as(u32, 3), FakeDisplays.size_calls);

    FakeDisplays.reset();
    FakeDisplays.sized = 2;
    FakeDisplays.actual = 2;
    FakeDisplays.fail_next = 1000;
    try std.testing.expectEqual(@as(usize, 0), win32.activePathsVia(FakeDisplays.api, &buf).len);
    try std.testing.expectEqual(@as(u32, win32.display_query_attempts), FakeDisplays.query_calls);
}

test "activePaths: no paths, too many paths and a topology that outgrows the buffers are unknown" {
    var buf: [win32.max_display_paths]input.DisplayPath = undefined;
    FakeDisplays.reset();
    try std.testing.expectEqual(@as(usize, 0), win32.activePathsVia(FakeDisplays.api, &buf).len);
    FakeDisplays.reset();
    FakeDisplays.sized = win32.max_display_paths + 1;
    FakeDisplays.actual = win32.max_display_paths + 1;
    try std.testing.expectEqual(@as(usize, 0), win32.activePathsVia(FakeDisplays.api, &buf).len);
    FakeDisplays.reset();
    FakeDisplays.sized = 2;
    FakeDisplays.grow_to = win32.max_display_paths + 1; // the query cannot hold it, whatever the retries
    try std.testing.expectEqual(@as(usize, 0), win32.activePathsVia(FakeDisplays.api, &buf).len);
    FakeDisplays.reset();
    FakeDisplays.sized = win32.max_display_paths;
    FakeDisplays.actual = win32.max_display_paths;
    try std.testing.expectEqual(@as(usize, win32.max_display_paths), win32.activePathsVia(FakeDisplays.api, &buf).len);
}

test "activePaths: another query error is unknown at once, and a source without a name is skipped" {
    var buf: [win32.max_display_paths]input.DisplayPath = undefined;
    FakeDisplays.reset();
    FakeDisplays.sized = 2;
    FakeDisplays.actual = 2;
    FakeDisplays.query_error = 87; // ERROR_INVALID_PARAMETER
    try std.testing.expectEqual(@as(usize, 0), win32.activePathsVia(FakeDisplays.api, &buf).len);
    try std.testing.expectEqual(@as(u32, 1), FakeDisplays.query_calls);
    FakeDisplays.reset();
    FakeDisplays.sized = 3;
    FakeDisplays.actual = 3;
    FakeDisplays.nameless = 1;
    const paths = win32.activePathsVia(FakeDisplays.api, &buf);
    try std.testing.expectEqual(@as(usize, 2), paths.len);
    try std.testing.expectEqual(@as(u32, 62), paths[1].rate_num);
}
