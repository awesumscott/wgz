//! Query sets (`docs/design/vulkan-backend.md`, slice c5). The port has timestamp query sets only: one is the backend's set of
//! timestamp queries (`hal.QuerySet`; a `VkQueryPool` on Vulkan), written by a render pass's `timestampWrites` and copied out by
//! `resolveQuerySet`. Occlusion sets are refused with an error that says so (nothing wgz or its consumers use needs them).
//!
//! `Destroy` marks the set destroyed at once and hands its pool to the device's deferred frees, keyed by the serial of the last
//! submission that wrote it. A command buffer holds a reference to every set it writes or resolves until its submission retires, so the
//! last release of a set never frees a pool the GPU is still using.
const std = @import("std");
const c = @import("c");
const hal = @import("hal.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;

const op_name = "wgpuDeviceCreateQuerySet";

/// WebGPU's `maxQuerySetCount`: the most queries one set holds.
pub const max_count: u32 = 4096;

/// The bytes one resolved query takes: a 64-bit tick count.
pub const result_bytes: u64 = 8;

/// `WGPU_QUERY_SET_INDEX_UNDEFINED`: a pass's begin or end index that writes nothing.
pub const undefined_index: u32 = std.math.maxInt(u32);

/// Why `desc` is no query set the port can make, or null. `has_feature` is whether the device was made with `timestamp_query`.
pub fn descriptorProblem(desc: *const c.WGPUQuerySetDescriptor, has_feature: bool) ?events.Message {
    switch (desc.type) {
        c.WGPUQueryType_Timestamp => {},
        c.WGPUQueryType_Occlusion => return .init("occlusion query sets are not supported by the port"),
        else => return .print("the query type {d} names no query type", .{desc.type}),
    }
    if (!has_feature) return .init("a timestamp query set needs the timestamp-query feature on the device");
    if (desc.count == 0 or desc.count > max_count) return .print("the count {d} is not from 1 to {d}", .{ desc.count, max_count });
    return null;
}

/// A query set.
pub const QuerySet = struct {
    object: object.Object,
    device: *Device,
    /// The number of queries; kept by an invalid set too, as the getter answers it.
    count: u32,
    /// The backend's queries; null for an invalid or destroyed set.
    hal: ?hal.QuerySet = null,
    /// The serial of the last submission that uses the pool (guarded by the device mutex).
    last_use_serial: u64 = 0,

    pub const kind: object.Kind = .query_set;

    /// A query set for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUQuerySetDescriptor) Allocator.Error!*QuerySet {
        const self = try dev.gpa().create(QuerySet);
        self.* = .{ .object = .init(.query_set), .device = dev, .count = desc.count };
        object.retain(dev);
        var lost: ?events.Entry = null;
        var problem: ?events.Message = null;
        if (dev.isLost()) {
            self.object.setState(.invalid);
        } else if (descriptorProblem(desc, dev.features.contains(.timestamp_query))) |m| {
            self.object.setState(.invalid);
            dev.fail(.validation, op_name, "{s}", .{m.text()});
        } else {
            dev.mutex.lock();
            if (dev.createQuerySetLocked(desc.count)) |q| {
                self.hal = q;
            } else |e| {
                if (e == error.DeviceLost) dev.loseOnError("creating a query set", e, &lost) else problem = .print("cannot create the query set: {t}", .{e});
            }
            dev.mutex.unlock();
            if (self.hal == null) self.object.setState(.invalid);
            if (lost) |e| dev.instance().deliver(e, dev.lostMode());
            if (problem) |m| dev.fail(.out_of_memory, op_name, "{s}", .{m.text()});
        }
        return self;
    }

    /// Frees the set once its last reference is gone: nothing uses it any more, so its queries go at the next retire.
    pub fn destroy(self: *QuerySet) void {
        const dev = self.device;
        dev.mutex.lock();
        self.releasePoolLocked();
        dev.mutex.unlock();
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Gives the queries to the device's deferred frees. Caller holds the mutex.
    fn releasePoolLocked(self: *QuerySet) void {
        const q = self.hal orelse return;
        self.device.freeQuerySetLocked(q, self.last_use_serial);
        self.hal = null;
    }

    /// `wgpuQuerySetDestroy`: the set is unusable from now on and its queries are freed once the GPU is done with them.
    pub fn destroyNow(self: *QuerySet) void {
        if (self.object.state() == .invalid) return;
        const dev = self.device;
        dev.mutex.lock();
        self.object.setState(.destroyed);
        self.releasePoolLocked();
        dev.mutex.unlock();
    }

    /// Why a call cannot use this set because of its state, or null.
    pub fn stateProblem(self: *const QuerySet) ?[]const u8 {
        return switch (self.object.state()) {
            .valid => null,
            .invalid => "the query set is invalid",
            .destroyed => "the query set was destroyed",
        };
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "a descriptor is a timestamp set of 1 to 4096 queries on a device with the feature" {
    var d: c.WGPUQuerySetDescriptor = .{ .type = c.WGPUQueryType_Timestamp, .count = 4 };
    try testing.expect(descriptorProblem(&d, true) == null);
    d.count = max_count;
    try testing.expect(descriptorProblem(&d, true) == null);
    d.count = 0;
    try testing.expectEqualStrings("the count 0 is not from 1 to 4096", descriptorProblem(&d, true).?.text());
    d.count = max_count + 1;
    try testing.expectEqualStrings("the count 4097 is not from 1 to 4096", descriptorProblem(&d, true).?.text());
    d.count = 4;
    try testing.expectEqualStrings("a timestamp query set needs the timestamp-query feature on the device", descriptorProblem(&d, false).?.text());
    d.type = c.WGPUQueryType_Occlusion;
    try testing.expectEqualStrings("occlusion query sets are not supported by the port", descriptorProblem(&d, true).?.text());
    d.type = 0x77;
    try testing.expectEqualStrings("the query type 119 names no query type", descriptorProblem(&d, true).?.text());
}
