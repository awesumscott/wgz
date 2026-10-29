//! Windows-only tests: a hidden parent window with a child surface, no user interaction.
const std = @import("std");
const gpu = @import("gpu.zig");
const win32 = @import("surface_win32.zig");
const input = @import("input.zig");

extern "user32" fn SendMessageW(win32.HWND, u32, usize, isize) callconv(.winapi) isize;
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
    const adapter = try instance.requestAdapter(.{ .backend_type = .d3d12 });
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
    rig.send(WM_KEYDOWN, 0xFF, keyLParam(0x7E, false, false, false));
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
