//! Vulkan's half of a sampler (`docs/design/d3d12-backend.md`, "Core and backends"): the `VkSampler` of a validated descriptor's
//! address modes, filters, lod clamps and comparison, with anisotropy clamped to what the device offers (1 without the
//! `samplerAnisotropy` feature).
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");

const vc = vk.c;

/// A Vulkan sampler.
pub const Sampler = struct {
    handle: vc.VkSampler,
};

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

/// The Vulkan compare op of a compare function, or null for `Undefined` and values that name none.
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

/// The anisotropy a device gives a sampler that asks for `asked`: 1 (off) without the feature, else at most what it supports.
pub fn anisotropy(asked: u16, enabled: bool, device_max: f32) f32 {
    if (!enabled) return 1;
    return @min(@as(f32, @floatFromInt(asked)), @max(device_max, 1));
}

/// The `VkSamplerCreateInfo` of `d`, a descriptor the core validated, on a device that has `anisotropy_enabled` up to
/// `max_anisotropy`.
pub fn createInfo(d: *const c.WGPUSamplerDescriptor, anisotropy_enabled: bool, max_anisotropy: f32) vc.VkSamplerCreateInfo {
    const wanted = anisotropy(d.maxAnisotropy, anisotropy_enabled, max_anisotropy);
    return .{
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
}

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

test "anisotropy is off without the feature and capped by the device" {
    try testing.expectEqual(@as(f32, 1), anisotropy(16, false, 16));
    try testing.expectEqual(@as(f32, 8), anisotropy(16, true, 8));
    try testing.expectEqual(@as(f32, 4), anisotropy(4, true, 16));
    try testing.expectEqual(@as(f32, 1), anisotropy(1, true, 16));
    try testing.expectEqual(@as(f32, 1), anisotropy(16, true, 0));
}
