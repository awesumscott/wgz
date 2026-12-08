//! Windows-only synthetic multi-touch for tests and the demo's `--inject`: touch `CreateSyntheticPointerDevice` digitizers
//! of `per_device` contacts each, and one `InjectSyntheticPointerInput` call per device and report (see `Injector.frame`).
const std = @import("std");
const sync = @import("wgz_input").sync;
const input = @import("wgz_input");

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
const flag_canceled = 0x8000;

/// Most contacts one `Injector` can carry: `input.max_contacts`, the most wgz's queues guarantee to deliver undrained.
pub const max_contacts = input.max_contacts;

/// Contacts one synthetic digitizer carries. The development machine (no touch digitizer) delivers nothing at all from an
/// injection call of 3 or more contacts, however many the device was created for (measured with 3 and 80 on devices of 3, 80
/// and 256, with the new-contact flag and without, with both feedback modes); 2 contacts per call are delivered faithfully,
/// and several devices side by side each deliver theirs with distinct pointer ids. So contacts are spread over devices of 2.
pub const per_device = 2;

const max_devices = max_contacts / per_device;

/// What one contact does in a report: `cancel` lifts it as withdrawn (an up with POINTER_FLAG_CANCELED, as palm rejection does).
pub const Phase = enum { down, update, up, cancel };

/// One contact in a report. `id` is the caller's contact number (stable across the reports of one touch); `x`, `y` are screen pixels.
pub const Contact = struct { id: u32, x: i32, y: i32, phase: Phase };

/// Why a call failed: the Win32 function and its `GetLastError`.
pub const Failure = struct { call: []const u8, code: u32 };

/// A set of synthetic touch digitizers that together carry up to `max_contacts` contacts: contact `id` lives on digitizer
/// `id / per_device`.
pub const Injector = struct {
    devs: [max_devices]?*anyopaque = @splat(null),
    count: u32,

    /// Creates the digitizers for `contacts` (1 to 256) simultaneous contacts, ids 0 to `contacts - 1`. On failure `last_failure` has the details.
    pub fn create(contacts: u32) error{CreateFailed}!Injector {
        std.debug.assert(contacts >= 1 and contacts <= max_contacts);
        var self: Injector = .{ .count = contacts };
        errdefer self.destroy();
        for (0..(contacts + per_device - 1) / per_device) |d| {
            self.devs[d] = CreateSyntheticPointerDevice(PT_TOUCH, per_device, FEEDBACK_NONE) orelse {
                last_failure = .{ .call = "CreateSyntheticPointerDevice", .code = GetLastError() };
                return error.CreateFailed;
            };
        }
        // New devices need a moment to register with the input stack: contacts injected at once are silently lost.
        sync.sleepMs(300);
        return self;
    }

    /// Destroys the devices.
    pub fn destroy(self: *Injector) void {
        for (&self.devs) |*d| {
            if (d.*) |dev| DestroySyntheticPointerDevice(dev);
            d.* = null;
        }
    }

    /// Injects one report: every contact in `contacts` (ids below the count given to `create`), one injection call per
    /// digitizer involved. Windows lifts a contact that is not refreshed within about 100 ms, so successive reports of a touch must
    /// follow each other on a short period. On failure `last_failure` has the details.
    pub fn frame(self: *Injector, contacts: []const Contact) error{InjectFailed}!void {
        std.debug.assert(contacts.len <= max_contacts);
        var infos: [per_device]POINTER_TYPE_INFO = undefined;
        for (0..(self.count + per_device - 1) / per_device) |d| {
            var n: u32 = 0;
            for (contacts) |c| {
                std.debug.assert(c.id < self.count);
                if (c.id / per_device != d) continue;
                infos[n] = pointerInfo(c);
                n += 1;
            }
            if (n == 0) continue;
            if (InjectSyntheticPointerInput(self.devs[d], &infos, n) == 0) {
                last_failure = .{ .call = "InjectSyntheticPointerInput", .code = GetLastError() };
                return error.InjectFailed;
            }
        }
    }
};

fn pointerInfo(c: Contact) POINTER_TYPE_INFO {
    var t = std.mem.zeroes(POINTER_TYPE_INFO);
    t.type = PT_TOUCH;
    const pi = &t.touchInfo.pointerInfo;
    pi.pointerType = PT_TOUCH;
    pi.pointerId = c.id % per_device;
    pi.pointerFlags = switch (c.phase) {
        .down => flag_new | flag_inrange | flag_incontact | flag_down,
        .update => flag_inrange | flag_incontact | flag_update,
        .up => flag_up,
        .cancel => flag_up | flag_canceled,
    };
    pi.ptPixelLocation = .{ .x = c.x, .y = c.y };
    pi.ptPixelLocationRaw = .{ .x = c.x, .y = c.y };
    t.touchInfo.touchMask = 1 | 2 | 4;
    t.touchInfo.orientation = 90;
    t.touchInfo.pressure = 512;
    t.touchInfo.rcContact = .{ .left = c.x - 2, .top = c.y - 2, .right = c.x + 2, .bottom = c.y + 2 };
    t.touchInfo.rcContactRaw = t.touchInfo.rcContact;
    return t;
}

/// Details of the most recent failed `create` or `frame` (test and demo code; single injecting thread).
pub var last_failure: Failure = .{ .call = "", .code = 0 };
