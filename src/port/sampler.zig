//! Samplers (`docs/design/vulkan-backend.md`, slice c4's list; made in c2 because the creation sweep of `fault_tests.zig` makes one).
//! A sampler is a `VkSampler` of the descriptor's address modes, filters, lod clamps and comparison; anisotropy is clamped to what the
//! device offers, which is 1 without the `samplerAnisotropy` feature. A bind group binds it (`bind_group.zig`); the sampler records
//! whether it compares and whether it filters, which the layout entry it meets is checked against.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;

const op_name = "wgpuDeviceCreateSampler";

/// The Vulkan address mode of `m` (`Undefined` is clamp to edge), or null for a value that names none.
pub fn addressMode(m: c.WGPUAddressMode) ?vc.VkSamplerAddressMode {
    return switch (m) {
        c.WGPUAddressMode_Undefined, c.WGPUAddressMode_ClampToEdge => vc.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
        c.WGPUAddressMode_Repeat => vc.VK_SAMPLER_ADDRESS_MODE_REPEAT,
        c.WGPUAddressMode_MirrorRepeat => vc.VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT,
        else => null,
    };
}

/// The Vulkan filter of `f` (`Undefined` is nearest), or null for a value that names none.
pub fn filter(f: c.WGPUFilterMode) ?vc.VkFilter {
    return switch (f) {
        c.WGPUFilterMode_Undefined, c.WGPUFilterMode_Nearest => vc.VK_FILTER_NEAREST,
        c.WGPUFilterMode_Linear => vc.VK_FILTER_LINEAR,
        else => null,
    };
}

/// The Vulkan mipmap mode of `f` (`Undefined` is nearest), or null for a value that names none.
pub fn mipmapMode(f: c.WGPUMipmapFilterMode) ?vc.VkSamplerMipmapMode {
    return switch (f) {
        c.WGPUMipmapFilterMode_Undefined, c.WGPUMipmapFilterMode_Nearest => vc.VK_SAMPLER_MIPMAP_MODE_NEAREST,
        c.WGPUMipmapFilterMode_Linear => vc.VK_SAMPLER_MIPMAP_MODE_LINEAR,
        else => null,
    };
}

/// The Vulkan compare operation of `f`, or null for a value that names none (`Undefined` means no comparison, which the caller
/// tests first).
pub fn compareOp(f: c.WGPUCompareFunction) ?vc.VkCompareOp {
    return switch (f) {
        c.WGPUCompareFunction_Never => vc.VK_COMPARE_OP_NEVER,
        c.WGPUCompareFunction_Less => vc.VK_COMPARE_OP_LESS,
        c.WGPUCompareFunction_Equal => vc.VK_COMPARE_OP_EQUAL,
        c.WGPUCompareFunction_LessEqual => vc.VK_COMPARE_OP_LESS_OR_EQUAL,
        c.WGPUCompareFunction_Greater => vc.VK_COMPARE_OP_GREATER,
        c.WGPUCompareFunction_NotEqual => vc.VK_COMPARE_OP_NOT_EQUAL,
        c.WGPUCompareFunction_GreaterEqual => vc.VK_COMPARE_OP_GREATER_OR_EQUAL,
        c.WGPUCompareFunction_Always => vc.VK_COMPARE_OP_ALWAYS,
        else => null,
    };
}

/// Why `d` is no sampler, or null: values that name nothing always, the WebGPU rules in validating builds.
pub fn descriptorProblem(d: *const c.WGPUSamplerDescriptor) ?events.Message {
    if (addressMode(d.addressModeU) == null or addressMode(d.addressModeV) == null or addressMode(d.addressModeW) == null) return .init("an address mode names no mode");
    if (filter(d.magFilter) == null or filter(d.minFilter) == null) return .init("a filter names no mode");
    if (mipmapMode(d.mipmapFilter) == null) return .init("the mipmap filter names no mode");
    if (d.compare != c.WGPUCompareFunction_Undefined and compareOp(d.compare) == null) return .print("the compare function {d} names no function", .{d.compare});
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

/// The anisotropy a device gives a sampler that asks for `asked`: 1 (off) without the feature, else at most what it supports.
pub fn anisotropy(asked: u16, enabled: bool, device_max: f32) f32 {
    if (!enabled) return 1;
    return @min(@as(f32, @floatFromInt(asked)), @max(device_max, 1));
}

/// A sampler.
pub const Sampler = struct {
    object: object.Object,
    device: *Device,
    /// Null for an invalid sampler.
    handle: vc.VkSampler = null,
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
        const wanted = anisotropy(d.maxAnisotropy, dev.adapter.desc.features.sampler_anisotropy, dev.adapter.desc.limits.maxSamplerAnisotropy);
        const info: vc.VkSamplerCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            .magFilter = filter(d.magFilter).?,
            .minFilter = filter(d.minFilter).?,
            .mipmapMode = mipmapMode(d.mipmapFilter).?,
            .addressModeU = addressMode(d.addressModeU).?,
            .addressModeV = addressMode(d.addressModeV).?,
            .addressModeW = addressMode(d.addressModeW).?,
            .anisotropyEnable = @intFromBool(wanted > 1),
            .maxAnisotropy = wanted,
            .compareEnable = @intFromBool(d.compare != c.WGPUCompareFunction_Undefined),
            .compareOp = if (d.compare == c.WGPUCompareFunction_Undefined) vc.VK_COMPARE_OP_ALWAYS else compareOp(d.compare).?,
            .minLod = d.lodMinClamp,
            .maxLod = d.lodMaxClamp,
            .borderColor = vc.VK_BORDER_COLOR_FLOAT_TRANSPARENT_BLACK,
        };
        vk.call(dev.fns.vkCreateSampler, .{ dev.handle, &info, null, &self.handle }) catch |e| {
            dev.failCreation(op_name, "sampler", e);
            return e;
        };
        self.comparison = d.compare != c.WGPUCompareFunction_Undefined;
        self.filtering = d.magFilter == c.WGPUFilterMode_Linear or d.minFilter == c.WGPUFilterMode_Linear or d.mipmapFilter == c.WGPUMipmapFilterMode_Linear;
    }

    /// Frees the sampler.
    pub fn destroy(self: *Sampler) void {
        const dev = self.device;
        if (self.handle != null) dev.fns.vkDestroySampler.?(dev.handle, self.handle, null);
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

test "address modes, filters and compare functions map to Vulkan's, with the Undefined defaults" {
    try testing.expectEqual(@as(?vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE), addressMode(c.WGPUAddressMode_Undefined));
    try testing.expectEqual(@as(?vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_REPEAT), addressMode(c.WGPUAddressMode_Repeat));
    try testing.expectEqual(@as(?vc.VkSamplerAddressMode, vc.VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT), addressMode(c.WGPUAddressMode_MirrorRepeat));
    try testing.expect(addressMode(0x77) == null);
    try testing.expectEqual(@as(?vc.VkFilter, vc.VK_FILTER_NEAREST), filter(c.WGPUFilterMode_Undefined));
    try testing.expectEqual(@as(?vc.VkFilter, vc.VK_FILTER_LINEAR), filter(c.WGPUFilterMode_Linear));
    try testing.expect(filter(0x77) == null);
    try testing.expectEqual(@as(?vc.VkSamplerMipmapMode, vc.VK_SAMPLER_MIPMAP_MODE_LINEAR), mipmapMode(c.WGPUMipmapFilterMode_Linear));
    try testing.expectEqual(@as(?vc.VkSamplerMipmapMode, vc.VK_SAMPLER_MIPMAP_MODE_NEAREST), mipmapMode(c.WGPUMipmapFilterMode_Undefined));
    try testing.expect(mipmapMode(0x77) == null);
    try testing.expectEqual(@as(?vc.VkCompareOp, vc.VK_COMPARE_OP_GREATER_OR_EQUAL), compareOp(c.WGPUCompareFunction_GreaterEqual));
    try testing.expectEqual(@as(?vc.VkCompareOp, vc.VK_COMPARE_OP_NEVER), compareOp(c.WGPUCompareFunction_Never));
    const all = [_]struct { c.WGPUCompareFunction, vc.VkCompareOp }{
        .{ c.WGPUCompareFunction_Less, vc.VK_COMPARE_OP_LESS },
        .{ c.WGPUCompareFunction_Equal, vc.VK_COMPARE_OP_EQUAL },
        .{ c.WGPUCompareFunction_LessEqual, vc.VK_COMPARE_OP_LESS_OR_EQUAL },
        .{ c.WGPUCompareFunction_Greater, vc.VK_COMPARE_OP_GREATER },
        .{ c.WGPUCompareFunction_NotEqual, vc.VK_COMPARE_OP_NOT_EQUAL },
        .{ c.WGPUCompareFunction_Always, vc.VK_COMPARE_OP_ALWAYS },
    };
    for (all) |e| try testing.expectEqual(@as(?vc.VkCompareOp, e[1]), compareOp(e[0]));
    try testing.expect(compareOp(c.WGPUCompareFunction_Undefined) == null);
}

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

test "anisotropy is off without the feature and capped by the device" {
    try testing.expectEqual(@as(f32, 1), anisotropy(16, false, 16));
    try testing.expectEqual(@as(f32, 8), anisotropy(16, true, 8));
    try testing.expectEqual(@as(f32, 4), anisotropy(4, true, 16));
    try testing.expectEqual(@as(f32, 1), anisotropy(1, true, 16));
    try testing.expectEqual(@as(f32, 1), anisotropy(16, true, 0));
}
