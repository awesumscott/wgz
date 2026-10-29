//! Windows-only synthetic multi-touch for tests and the demo's `--inject`: a touch `CreateSyntheticPointerDevice` and one
//! `InjectSyntheticPointerInput` call per report carrying all its contacts (see `Injector.frame`). Windows accepts 1 to 256
//! simultaneous contacts per device.
const std = @import("std");
const sync = @import("sync.zig");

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
/// `POINTER_TYPE_INFO` of type touch (the union is as large as its touch member).
const POINTER_TYPE_INFO = extern struct { type: u32, touchInfo: POINTER_TOUCH_INFO };

extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "user32" fn CreateSyntheticPointerDevice(u32, u32, u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn DestroySyntheticPointerDevice(?*anyopaque) callconv(.winapi) void;
extern "user32" fn InjectSyntheticPointerInput(?*anyopaque, [*]const POINTER_TYPE_INFO, u32) callconv(.winapi) i32;

const PT_TOUCH = 2;
const FEEDBACK_NONE = 3;
const flag_new = 0x1;
const flag_inrange = 0x2;
const flag_incontact = 0x4;
const flag_down = 0x10000;
const flag_update = 0x20000;
const flag_up = 0x40000;

/// Most contacts one device (and one `frame` call) can carry.
pub const max_contacts = 256;

/// What one contact does in a report.
pub const Phase = enum { down, update, up };

/// One contact in a report. `id` is the caller's contact number (stable across the reports of one touch); `x`, `y` are screen pixels.
pub const Contact = struct { id: u32, x: i32, y: i32, phase: Phase };

/// Why a call failed: the Win32 function and its `GetLastError`.
pub const Failure = struct { call: []const u8, code: u32 };

/// A synthetic touch digitizer.
pub const Injector = struct {
    dev: *anyopaque,

    /// Creates a touch device that can hold `contacts` (1 to 256) simultaneous contacts. On failure `last_failure` has the details.
    pub fn create(contacts: u32) error{CreateFailed}!Injector {
        std.debug.assert(contacts >= 1 and contacts <= max_contacts);
        const dev = CreateSyntheticPointerDevice(PT_TOUCH, contacts, FEEDBACK_NONE) orelse {
            last_failure = .{ .call = "CreateSyntheticPointerDevice", .code = GetLastError() };
            return error.CreateFailed;
        };
        // The new device needs a moment to register with the input stack: contacts injected at once are silently lost.
        sync.sleepMs(300);
        return .{ .dev = dev };
    }

    /// Destroys the device.
    pub fn destroy(self: *Injector) void {
        DestroySyntheticPointerDevice(self.dev);
    }

    /// Injects one report: all `contacts` (at most 256) in one injection call. On failure `last_failure` has the details.
    pub fn frame(self: *Injector, contacts: []const Contact) error{InjectFailed}!void {
        std.debug.assert(contacts.len <= max_contacts);
        var infos: [max_contacts]POINTER_TYPE_INFO = undefined;
        for (contacts, 0..) |c, i| {
            var t = std.mem.zeroes(POINTER_TYPE_INFO);
            t.type = PT_TOUCH;
            const pi = &t.touchInfo.pointerInfo;
            pi.pointerType = PT_TOUCH;
            pi.pointerId = c.id;
            pi.pointerFlags = switch (c.phase) {
                .down => flag_new | flag_inrange | flag_incontact | flag_down,
                .update => flag_inrange | flag_incontact | flag_update,
                .up => flag_up,
            };
            pi.ptPixelLocation = .{ .x = c.x, .y = c.y };
            pi.ptPixelLocationRaw = .{ .x = c.x, .y = c.y };
            t.touchInfo.touchMask = 1 | 2 | 4;
            t.touchInfo.orientation = 90;
            t.touchInfo.pressure = 512;
            t.touchInfo.rcContact = .{ .left = c.x - 2, .top = c.y - 2, .right = c.x + 2, .bottom = c.y + 2 };
            t.touchInfo.rcContactRaw = t.touchInfo.rcContact;
            infos[i] = t;
        }
        if (InjectSyntheticPointerInput(self.dev, &infos, @intCast(contacts.len)) == 0) {
            last_failure = .{ .call = "InjectSyntheticPointerInput", .code = GetLastError() };
            return error.InjectFailed;
        }
    }
};

/// Details of the most recent failed `create` or `frame` (test and demo code; single injecting thread).
pub var last_failure: Failure = .{ .call = "", .code = 0 };
