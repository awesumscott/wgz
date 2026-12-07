//! Samplers (`docs/design/vulkan-backend.md`, slice c4's list; made in c2 because the creation sweep of `fault_tests.zig` makes one).
//! A sampler is the backend's (`hal.Sampler`) of the descriptor's address modes, filters, lod clamps and comparison; anisotropy is
//! clamped to what the device offers, which for Vulkan is 1 without the `samplerAnisotropy` feature. A bind group binds it (`bind_group.zig`); the sampler records
//! whether it compares and whether it filters, which the layout entry it meets is checked against.
const std = @import("std");
const c = @import("c");
const hal = @import("hal.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;

const op_name = "wgpuDeviceCreateSampler";

/// Whether `m` names an address mode (`Undefined` is clamp to edge).
pub fn knownAddressMode(m: c.WGPUAddressMode) bool {
    return switch (m) {
        c.WGPUAddressMode_Undefined, c.WGPUAddressMode_ClampToEdge, c.WGPUAddressMode_Repeat, c.WGPUAddressMode_MirrorRepeat => true,
        else => false,
    };
}

/// Whether `f` names a filter (`Undefined` is nearest).
pub fn knownFilter(f: c.WGPUFilterMode) bool {
    return switch (f) {
        c.WGPUFilterMode_Undefined, c.WGPUFilterMode_Nearest, c.WGPUFilterMode_Linear => true,
        else => false,
    };
}

/// Whether `f` names a mipmap filter (`Undefined` is nearest).
pub fn knownMipmapFilter(f: c.WGPUMipmapFilterMode) bool {
    return switch (f) {
        c.WGPUMipmapFilterMode_Undefined, c.WGPUMipmapFilterMode_Nearest, c.WGPUMipmapFilterMode_Linear => true,
        else => false,
    };
}

/// Whether `f` names a compare function (`Undefined` names none).
pub fn knownCompare(f: c.WGPUCompareFunction) bool {
    return switch (f) {
        c.WGPUCompareFunction_Never, c.WGPUCompareFunction_Less, c.WGPUCompareFunction_Equal, c.WGPUCompareFunction_LessEqual, c.WGPUCompareFunction_Greater, c.WGPUCompareFunction_NotEqual, c.WGPUCompareFunction_GreaterEqual, c.WGPUCompareFunction_Always => true,
        else => false,
    };
}

/// Why `d` is no sampler, or null: values that name nothing always, the WebGPU rules in validating builds.
pub fn descriptorProblem(d: *const c.WGPUSamplerDescriptor) ?events.Message {
    if (!knownAddressMode(d.addressModeU) or !knownAddressMode(d.addressModeV) or !knownAddressMode(d.addressModeW)) return .init("an address mode names no mode");
    if (!knownFilter(d.magFilter) or !knownFilter(d.minFilter)) return .init("a filter names no mode");
    if (!knownMipmapFilter(d.mipmapFilter)) return .init("the mipmap filter names no mode");
    if (d.compare != c.WGPUCompareFunction_Undefined and !knownCompare(d.compare)) return .print("the compare function {d} names no function", .{d.compare});
    if (!errors.validation) return null;
    // Written so that a NaN fails.
    if (!(d.lodMinClamp >= 0)) return .print("the lod minimum {d} is not a number from 0 up", .{d.lodMinClamp});
    if (!(d.lodMaxClamp >= d.lodMinClamp)) return .print("the lod maximum {d} is below the minimum {d}", .{ d.lodMaxClamp, d.lodMinClamp });
    if (d.maxAnisotropy < 1) return .init("maxAnisotropy is below 1");
    if (d.maxAnisotropy > 1 and (d.magFilter != c.WGPUFilterMode_Linear or d.minFilter != c.WGPUFilterMode_Linear or d.mipmapFilter != c.WGPUMipmapFilterMode_Linear)) {
        return .print("maxAnisotropy {d} needs linear mag, min and mipmap filters", .{d.maxAnisotropy});
    }
    return null;
}

/// A sampler.
pub const Sampler = struct {
    object: object.Object,
    device: *Device,
    /// The backend's sampler; null for an invalid one.
    hal: ?hal.Sampler = null,
    /// Whether it compares (`compare` was set), and whether any of its filters is linear (what a `non-filtering` binding forbids).
    comparison: bool = false,
    filtering: bool = false,

    pub const kind: object.Kind = .sampler;

    /// A sampler for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUSamplerDescriptor) Allocator.Error!*Sampler {
        const self = try dev.gpa().create(Sampler);
        self.* = .{ .object = .init(.sampler), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, op_name, "out of memory", .{});
        };
        return self;
    }

    fn build(self: *Sampler, d: *const c.WGPUSamplerDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        if (descriptorProblem(d)) |m| {
            dev.fail(.validation, op_name, "{s}", .{m.text()});
            return error.Invalid;
        }
        self.hal = dev.hal.createSampler(d) catch |e| {
            dev.failCreation(op_name, "sampler", e);
            return e;
        };
        self.comparison = d.compare != c.WGPUCompareFunction_Undefined;
        self.filtering = d.magFilter == c.WGPUFilterMode_Linear or d.minFilter == c.WGPUFilterMode_Linear or d.mipmapFilter == c.WGPUMipmapFilterMode_Linear;
    }

    /// Frees the sampler.
    pub fn destroy(self: *Sampler) void {
        const dev = self.device;
        if (self.hal) |s| dev.hal.destroySampler(s);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Why a call cannot use this sampler because of its state, or null.
    pub fn stateProblem(self: *const Sampler) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the sampler is invalid";
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn plain() c.WGPUSamplerDescriptor {
    return .{ .lodMaxClamp = 32, .maxAnisotropy = 1 };
}

test "descriptor rules: names, lod range, anisotropy needs linear filters" {
    if (!errors.validation) return error.SkipZigTest;
    var d = plain();
    try testing.expect(descriptorProblem(&d) == null);
    d.addressModeV = 0x77;
    try testing.expectEqualStrings("an address mode names no mode", descriptorProblem(&d).?.text());
    d = plain();
    d.minFilter = 0x77;
    try testing.expectEqualStrings("a filter names no mode", descriptorProblem(&d).?.text());
    d = plain();
    d.mipmapFilter = 0x77;
    try testing.expectEqualStrings("the mipmap filter names no mode", descriptorProblem(&d).?.text());
    d = plain();
    d.compare = 0x77;
    try testing.expectEqualStrings("the compare function 119 names no function", descriptorProblem(&d).?.text());
    d.compare = c.WGPUCompareFunction_Less;
    try testing.expect(descriptorProblem(&d) == null);
    d = plain();
    d.lodMinClamp = -1;
    try testing.expect(std.mem.indexOf(u8, descriptorProblem(&d).?.text(), "lod minimum") != null);
    d.lodMinClamp = std.math.nan(f32);
    try testing.expect(descriptorProblem(&d) != null);
    d = plain();
    d.lodMinClamp = 4;
    d.lodMaxClamp = 2;
    try testing.expect(std.mem.indexOf(u8, descriptorProblem(&d).?.text(), "lod maximum") != null);
    d = plain();
    d.maxAnisotropy = 0;
    try testing.expectEqualStrings("maxAnisotropy is below 1", descriptorProblem(&d).?.text());
    d.maxAnisotropy = 4;
    try testing.expectEqualStrings("maxAnisotropy 4 needs linear mag, min and mipmap filters", descriptorProblem(&d).?.text());
    d.magFilter = c.WGPUFilterMode_Linear;
    d.minFilter = c.WGPUFilterMode_Linear;
    d.mipmapFilter = c.WGPUMipmapFilterMode_Linear;
    try testing.expect(descriptorProblem(&d) == null);
}

test "the names a descriptor may give are the modes, filters and functions webgpu.h has" {
    try testing.expect(knownAddressMode(c.WGPUAddressMode_Undefined) and knownAddressMode(c.WGPUAddressMode_MirrorRepeat) and !knownAddressMode(0x77));
    try testing.expect(knownFilter(c.WGPUFilterMode_Undefined) and knownFilter(c.WGPUFilterMode_Linear) and !knownFilter(0x77));
    try testing.expect(knownMipmapFilter(c.WGPUMipmapFilterMode_Undefined) and knownMipmapFilter(c.WGPUMipmapFilterMode_Linear) and !knownMipmapFilter(0x77));
    try testing.expect(knownCompare(c.WGPUCompareFunction_Never) and knownCompare(c.WGPUCompareFunction_Always) and !knownCompare(c.WGPUCompareFunction_Undefined) and !knownCompare(0x77));
}
