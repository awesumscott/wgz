//! Vulkan's side of the format table (`docs/design/d3d12-backend.md`, "Formats"): the VkFormats that can back each WebGPU format
//! (with the depth and stencil fallbacks), the `optimalTilingFeatures` the device reports for them, and the neutral `format.Caps`
//! they give, filled once per adapter into a `format.Formats`. Pure: the device's answers come in as a `Props`.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const format = @import("../format.zig");

const vc = vk.c;
const Resolved = format.Resolved;
const Caps = format.Caps;

/// The VkFormats that can back the WebGPU format `f`, best first; empty for a format the table does not have. The first one the
/// device supports as a usable image is taken (a depth-stencil one must also be a depth-stencil attachment).
fn candidatesFor(f: c.WGPUTextureFormat) []const vc.VkFormat {
    return switch (f) {
        c.WGPUTextureFormat_R8Unorm => &.{vc.VK_FORMAT_R8_UNORM},
        c.WGPUTextureFormat_R8Snorm => &.{vc.VK_FORMAT_R8_SNORM},
        c.WGPUTextureFormat_R8Uint => &.{vc.VK_FORMAT_R8_UINT},
        c.WGPUTextureFormat_R8Sint => &.{vc.VK_FORMAT_R8_SINT},
        c.WGPUTextureFormat_R16Unorm => &.{vc.VK_FORMAT_R16_UNORM},
        c.WGPUTextureFormat_R16Snorm => &.{vc.VK_FORMAT_R16_SNORM},
        c.WGPUTextureFormat_R16Uint => &.{vc.VK_FORMAT_R16_UINT},
        c.WGPUTextureFormat_R16Sint => &.{vc.VK_FORMAT_R16_SINT},
        c.WGPUTextureFormat_R16Float => &.{vc.VK_FORMAT_R16_SFLOAT},
        c.WGPUTextureFormat_RG8Unorm => &.{vc.VK_FORMAT_R8G8_UNORM},
        c.WGPUTextureFormat_RG8Snorm => &.{vc.VK_FORMAT_R8G8_SNORM},
        c.WGPUTextureFormat_RG8Uint => &.{vc.VK_FORMAT_R8G8_UINT},
        c.WGPUTextureFormat_RG8Sint => &.{vc.VK_FORMAT_R8G8_SINT},
        c.WGPUTextureFormat_R32Float => &.{vc.VK_FORMAT_R32_SFLOAT},
        c.WGPUTextureFormat_R32Uint => &.{vc.VK_FORMAT_R32_UINT},
        c.WGPUTextureFormat_R32Sint => &.{vc.VK_FORMAT_R32_SINT},
        c.WGPUTextureFormat_RG16Unorm => &.{vc.VK_FORMAT_R16G16_UNORM},
        c.WGPUTextureFormat_RG16Snorm => &.{vc.VK_FORMAT_R16G16_SNORM},
        c.WGPUTextureFormat_RG16Uint => &.{vc.VK_FORMAT_R16G16_UINT},
        c.WGPUTextureFormat_RG16Sint => &.{vc.VK_FORMAT_R16G16_SINT},
        c.WGPUTextureFormat_RG16Float => &.{vc.VK_FORMAT_R16G16_SFLOAT},
        c.WGPUTextureFormat_RGBA8Unorm => &.{vc.VK_FORMAT_R8G8B8A8_UNORM},
        c.WGPUTextureFormat_RGBA8UnormSrgb => &.{vc.VK_FORMAT_R8G8B8A8_SRGB},
        c.WGPUTextureFormat_RGBA8Snorm => &.{vc.VK_FORMAT_R8G8B8A8_SNORM},
        c.WGPUTextureFormat_RGBA8Uint => &.{vc.VK_FORMAT_R8G8B8A8_UINT},
        c.WGPUTextureFormat_RGBA8Sint => &.{vc.VK_FORMAT_R8G8B8A8_SINT},
        c.WGPUTextureFormat_BGRA8Unorm => &.{vc.VK_FORMAT_B8G8R8A8_UNORM},
        c.WGPUTextureFormat_BGRA8UnormSrgb => &.{vc.VK_FORMAT_B8G8R8A8_SRGB},
        c.WGPUTextureFormat_RGB10A2Uint => &.{vc.VK_FORMAT_A2B10G10R10_UINT_PACK32},
        c.WGPUTextureFormat_RGB10A2Unorm => &.{vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32},
        c.WGPUTextureFormat_RG11B10Ufloat => &.{vc.VK_FORMAT_B10G11R11_UFLOAT_PACK32},
        c.WGPUTextureFormat_RG32Float => &.{vc.VK_FORMAT_R32G32_SFLOAT},
        c.WGPUTextureFormat_RGBA16Unorm => &.{vc.VK_FORMAT_R16G16B16A16_UNORM},
        c.WGPUTextureFormat_RGBA16Snorm => &.{vc.VK_FORMAT_R16G16B16A16_SNORM},
        c.WGPUTextureFormat_RGBA16Uint => &.{vc.VK_FORMAT_R16G16B16A16_UINT},
        c.WGPUTextureFormat_RGBA16Sint => &.{vc.VK_FORMAT_R16G16B16A16_SINT},
        c.WGPUTextureFormat_RGBA16Float => &.{vc.VK_FORMAT_R16G16B16A16_SFLOAT},
        c.WGPUTextureFormat_RGBA32Uint => &.{vc.VK_FORMAT_R32G32B32A32_UINT},
        c.WGPUTextureFormat_RGBA32Sint => &.{vc.VK_FORMAT_R32G32B32A32_SINT},
        c.WGPUTextureFormat_RGBA32Float => &.{vc.VK_FORMAT_R32G32B32A32_SFLOAT},
        c.WGPUTextureFormat_Depth16Unorm => &.{vc.VK_FORMAT_D16_UNORM},
        c.WGPUTextureFormat_Stencil8 => &.{ vc.VK_FORMAT_S8_UINT, vc.VK_FORMAT_D24_UNORM_S8_UINT, vc.VK_FORMAT_D32_SFLOAT_S8_UINT },
        c.WGPUTextureFormat_Depth24Plus => &.{ vc.VK_FORMAT_X8_D24_UNORM_PACK32, vc.VK_FORMAT_D32_SFLOAT },
        c.WGPUTextureFormat_Depth24PlusStencil8 => &.{ vc.VK_FORMAT_D24_UNORM_S8_UINT, vc.VK_FORMAT_D32_SFLOAT_S8_UINT },
        c.WGPUTextureFormat_Depth32Float => &.{vc.VK_FORMAT_D32_SFLOAT},
        c.WGPUTextureFormat_Depth32FloatStencil8 => &.{vc.VK_FORMAT_D32_SFLOAT_S8_UINT},
        else => &.{},
    };
}

/// The candidates of each row of `format.table`, in its order.
const row_candidates = blk: {
    var rows: [format.table.len][]const vc.VkFormat = undefined;
    for (format.table, &rows) |s, *r| {
        r.* = candidatesFor(s.format);
        if (r.len == 0) @compileError("no VkFormat for " ++ s.name);
    }
    break :blk rows;
};

/// Every VkFormat any row can use, each once, in the order the rows first name them.
const candidates = blk: {
    @setEvalBranchQuota(10_000);
    var list: [64]vc.VkFormat = undefined;
    var n: usize = 0;
    for (row_candidates) |row| {
        for (row) |cand| {
            const seen = for (list[0..n]) |x| {
                if (x == cand) break true;
            } else false;
            if (!seen) {
                list[n] = cand;
                n += 1;
            }
        }
    }
    const out = list[0..n].*;
    break :blk out;
};

/// The `optimalTilingFeatures` of each candidate VkFormat.
pub const Props = struct {
    features: [candidates.len]vc.VkFormatFeatureFlags = @splat(std.math.maxInt(vc.VkFormatFeatureFlags)),

    /// The features of `f`; 0 for a format no row uses.
    pub fn get(self: *const Props, f: vc.VkFormat) vc.VkFormatFeatureFlags {
        for (candidates, 0..) |cand, i| {
            if (cand == f) return self.features[i];
        }
        return 0;
    }

    /// Sets the features of `f` (a test hook; a no-op for a format no row uses).
    pub fn set(self: *Props, f: vc.VkFormat, features: vc.VkFormatFeatureFlags) void {
        for (candidates, 0..) |cand, i| {
            if (cand == f) self.features[i] = features;
        }
    }

    /// Asks the driver about every candidate through `fns.vkGetPhysicalDeviceFormatProperties`.
    pub fn query(fns: anytype, physical: vc.VkPhysicalDevice) Props {
        var p: Props = undefined;
        for (candidates, 0..) |cand, i| {
            var fp: vc.VkFormatProperties = .{};
            fns.vkGetPhysicalDeviceFormatProperties.?(physical, cand, &fp);
            p.features[i] = fp.optimalTilingFeatures;
        }
        return p;
    }
};

/// The sample counts Vulkan supports per kind of image, as `VkSampleCountFlags` (`VkPhysicalDeviceLimits` and
/// `VkPhysicalDeviceVulkan12Properties.framebufferIntegerColorSampleCounts`). The defaults have four samples everywhere.
pub const SampleCounts = struct {
    const one_and_four = vc.VK_SAMPLE_COUNT_1_BIT | vc.VK_SAMPLE_COUNT_4_BIT;
    color: vc.VkSampleCountFlags = one_and_four,
    integer_color: vc.VkSampleCountFlags = one_and_four,
    depth: vc.VkSampleCountFlags = one_and_four,
    stencil: vc.VkSampleCountFlags = one_and_four,
    sampled_color: vc.VkSampleCountFlags = one_and_four,
    sampled_integer: vc.VkSampleCountFlags = one_and_four,
    sampled_depth: vc.VkSampleCountFlags = one_and_four,
    sampled_stencil: vc.VkSampleCountFlags = one_and_four,

    /// The counts of a device with `limits` and `integer_color` (`framebufferIntegerColorSampleCounts`).
    pub fn of(limits: *const vc.VkPhysicalDeviceLimits, integer_color: vc.VkSampleCountFlags) SampleCounts {
        return .{
            .color = limits.framebufferColorSampleCounts,
            .integer_color = integer_color,
            .depth = limits.framebufferDepthSampleCounts,
            .stencil = limits.framebufferStencilSampleCounts,
            .sampled_color = limits.sampledImageColorSampleCounts,
            .sampled_integer = limits.sampledImageIntegerSampleCounts,
            .sampled_depth = limits.sampledImageDepthSampleCounts,
            .sampled_stencil = limits.sampledImageStencilSampleCounts,
        };
    }
};

const feature_sampled: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
const feature_storage: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT;
const feature_filter_linear: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT;
const feature_color: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT;
const feature_blend: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT;
const feature_depth_stencil: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT;
const feature_transfer_src: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT;
const feature_transfer_dst: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;

/// The aspects of an image of VkFormat `f` (a `stencil8` texture on `D24_UNORM_S8_UINT` has depth too).
fn aspectsOf(f: vc.VkFormat) vc.VkImageAspectFlags {
    return switch (f) {
        vc.VK_FORMAT_D16_UNORM, vc.VK_FORMAT_X8_D24_UNORM_PACK32, vc.VK_FORMAT_D32_SFLOAT => vc.VK_IMAGE_ASPECT_DEPTH_BIT,
        vc.VK_FORMAT_S8_UINT => vc.VK_IMAGE_ASPECT_STENCIL_BIT,
        vc.VK_FORMAT_D24_UNORM_S8_UINT, vc.VK_FORMAT_D32_SFLOAT_S8_UINT => vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT,
        else => vc.VK_IMAGE_ASPECT_COLOR_BIT,
    };
}

/// The VkFormat of a resolved format.
pub fn vkFormat(r: Resolved) vc.VkFormat {
    return @intCast(r.native);
}

/// The aspects the Vulkan image of `r` has.
pub fn imageAspects(r: Resolved) vc.VkImageAspectFlags {
    return aspectsOf(vkFormat(r));
}

/// The Vulkan aspect mask of `aspect` on the image of `r`. `all` is every aspect the image has; a copy of a color or
/// single-aspect format uses it too.
pub fn aspectMask(r: Resolved, aspect: format.Aspect) vc.VkImageAspectFlags {
    return switch (aspect) {
        .all => imageAspects(r),
        .depth => vc.VK_IMAGE_ASPECT_DEPTH_BIT,
        .stencil => vc.VK_IMAGE_ASPECT_STENCIL_BIT,
    };
}

/// Whether an image of `vkf` with sample counts `counts` can have four samples, as an attachment (`attachment`) or as a sampled
/// image. Vulkan's "Supported Sample Counts" makes the image's counts those of each kind its aspects are: color (or integer
/// color), depth and stencil.
fn fourSamples(vkf: vc.VkFormat, s: *const format.Spec, counts: SampleCounts, attachment: bool) bool {
    const aspects = aspectsOf(vkf);
    const integer = s.sample == .uint or s.sample == .sint;
    var have: vc.VkSampleCountFlags = vc.VK_SAMPLE_COUNT_4_BIT;
    if (attachment) {
        if (aspects & vc.VK_IMAGE_ASPECT_COLOR_BIT != 0) have &= if (integer) counts.integer_color else counts.color;
        if (aspects & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) have &= counts.depth;
        if (aspects & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) have &= counts.stencil;
    } else {
        if (aspects & vc.VK_IMAGE_ASPECT_COLOR_BIT != 0) have &= if (integer) counts.sampled_integer else counts.sampled_color;
        if (aspects & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) have &= counts.sampled_depth;
        if (aspects & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) have &= counts.sampled_stencil;
    }
    return have != 0;
}

/// The neutral capabilities of row `s` on VkFormat `vkf` with `features` and `counts`. Vulkan reads and writes a storage image
/// whose shader declares its format with nothing more, so a storage image is both storage capabilities; every format the spec
/// lets resolve resolves.
pub fn capsOf(s: *const format.Spec, vkf: vc.VkFormat, features: vc.VkFormatFeatureFlags, counts: SampleCounts) Caps {
    var caps: Caps = .empty;
    const map = [_]struct { vc.VkFormatFeatureFlags, format.Cap }{
        .{ feature_sampled, .sampled },
        .{ feature_filter_linear, .filter_linear },
        .{ feature_color, .color_attachment },
        .{ feature_blend, .blend },
        .{ feature_depth_stencil, .depth_stencil_attachment },
        .{ feature_storage, .storage_write },
        .{ feature_storage, .storage_read_write },
    };
    for (map) |m| if (features & m[0] != 0) caps.insert(m[1]);
    if (fourSamples(vkf, s, counts, true)) caps.insert(.four_samples);
    if (fourSamples(vkf, s, counts, false)) caps.insert(.four_samples_sampled);
    if (format.resolvable(s)) caps.insert(.resolve);
    return caps;
}

/// The device's version of row `i` of the table: the first candidate that is a usable image (a transfer source and destination,
/// which every texture needs for zero-init and copies) and, for a depth-stencil format, a depth-stencil attachment. `depth24plus`
/// falls back from `X8_D24` to `D32`, `stencil8` from `S8_UINT` to either combined format.
fn nativeOf(i: usize, props: *const Props, counts: SampleCounts) ?format.Native {
    const s = &format.table[i];
    const usable = feature_transfer_src | feature_transfer_dst;
    for (row_candidates[i]) |cand| {
        const features = props.get(cand);
        if (features & usable != usable) continue;
        if (s.isDepthStencil() and features & feature_depth_stencil == 0) continue;
        return .{ .native = @intCast(cand), .caps = capsOf(s, cand, features, counts) };
    }
    return null;
}

/// What a device with `props` and `counts` offers of every format of the table.
pub fn formatsOf(props: *const Props, counts: SampleCounts) format.Formats {
    var out: format.Formats = .none;
    for (&out.entries, 0..) |*e, i| e.* = nativeOf(i, props, counts);
    return out;
}

// ---------------------------------------------------------------- tests

const t = std.testing;

fn resolveIn(f: c.WGPUTextureFormat, props: *const Props) ?Resolved {
    const formats = formatsOf(props, .{});
    return format.resolve(f, &formats);
}

test "color formats map to their VkFormat" {
    const props: Props = .{};
    const cases = [_]struct { c.WGPUTextureFormat, vc.VkFormat }{
        .{ c.WGPUTextureFormat_RGBA8Unorm, vc.VK_FORMAT_R8G8B8A8_UNORM },
        .{ c.WGPUTextureFormat_BGRA8UnormSrgb, vc.VK_FORMAT_B8G8R8A8_SRGB },
        .{ c.WGPUTextureFormat_RGB10A2Unorm, vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32 },
        .{ c.WGPUTextureFormat_RGBA16Float, vc.VK_FORMAT_R16G16B16A16_SFLOAT },
        .{ c.WGPUTextureFormat_R32Float, vc.VK_FORMAT_R32_SFLOAT },
        .{ c.WGPUTextureFormat_RG8Unorm, vc.VK_FORMAT_R8G8_UNORM },
    };
    for (cases) |cs| {
        const r = resolveIn(cs[0], &props).?;
        try t.expectEqual(cs[1], vkFormat(r));
        try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_COLOR_BIT), imageAspects(r));
    }
    try t.expect(resolveIn(c.WGPUTextureFormat_BC7RGBAUnorm, &props) == null);
    try t.expectEqual(@as(usize, 0), (comptime candidatesFor(c.WGPUTextureFormat_BC7RGBAUnorm)).len);
}

test "depth24plus falls back from X8_D24 to D32 when X8_D24 is not a depth attachment" {
    var props: Props = .{};
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_X8_D24_UNORM_PACK32), vkFormat(resolveIn(c.WGPUTextureFormat_Depth24Plus, &props).?));
    props.set(vc.VK_FORMAT_X8_D24_UNORM_PACK32, feature_sampled | feature_transfer_src | feature_transfer_dst);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT), vkFormat(resolveIn(c.WGPUTextureFormat_Depth24Plus, &props).?));
    props.set(vc.VK_FORMAT_D32_SFLOAT, 0);
    try t.expect(resolveIn(c.WGPUTextureFormat_Depth24Plus, &props) == null);
}

test "depth24plus-stencil8 falls back from D24S8 to D32S8" {
    var props: Props = .{};
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), vkFormat(resolveIn(c.WGPUTextureFormat_Depth24PlusStencil8, &props).?));
    props.set(vc.VK_FORMAT_D24_UNORM_S8_UINT, 0);
    const r = resolveIn(c.WGPUTextureFormat_Depth24PlusStencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), vkFormat(r));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT), imageAspects(r));
}

test "stencil8 uses S8_UINT, else either combined format (Arc has no S8_UINT)" {
    var props: Props = .{};
    const first = resolveIn(c.WGPUTextureFormat_Stencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_S8_UINT), vkFormat(first));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), imageAspects(first));
    props.set(vc.VK_FORMAT_S8_UINT, 0);
    const second = resolveIn(c.WGPUTextureFormat_Stencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), vkFormat(second));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT), imageAspects(second));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), aspectMask(second, .stencil));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT), aspectMask(second, .depth));
    try t.expectEqual(imageAspects(second), aspectMask(second, .all));
    props.set(vc.VK_FORMAT_D24_UNORM_S8_UINT, 0);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), vkFormat(resolveIn(c.WGPUTextureFormat_Stencil8, &props).?));
}

test "a format the device cannot copy to and from, or a depth-stencil one that is no attachment, is no format" {
    var props: Props = .{};
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, feature_sampled | feature_color | feature_transfer_src);
    try t.expect(resolveIn(c.WGPUTextureFormat_RGBA8Unorm, &props) == null);
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, feature_sampled | feature_color | feature_transfer_src | feature_transfer_dst);
    try t.expect(resolveIn(c.WGPUTextureFormat_RGBA8Unorm, &props) != null);
    props.set(vc.VK_FORMAT_D16_UNORM, feature_sampled | feature_transfer_src | feature_transfer_dst);
    try t.expect(resolveIn(c.WGPUTextureFormat_Depth16Unorm, &props) == null);
}

test "each format feature gives its capability, a storage image both storage ones, and the spec says what resolves" {
    const usable = feature_transfer_src | feature_transfer_dst;
    const rgba = format.spec(c.WGPUTextureFormat_RGBA8Unorm).?;
    const rgba_vk = vc.VK_FORMAT_R8G8B8A8_UNORM;
    const cases = [_]struct { vc.VkFormatFeatureFlags, []const format.Cap }{
        .{ feature_sampled, &.{.sampled} },
        .{ feature_filter_linear, &.{.filter_linear} },
        .{ feature_color, &.{.color_attachment} },
        .{ feature_blend, &.{.blend} },
        .{ feature_depth_stencil, &.{.depth_stencil_attachment} },
        .{ feature_storage, &.{ .storage_write, .storage_read_write } },
    };
    const base = Caps.initMany(&.{ .four_samples, .four_samples_sampled, .resolve });
    try t.expect(capsOf(rgba, rgba_vk, usable, .{}).eql(base));
    for (cases) |cs| try t.expect(capsOf(rgba, rgba_vk, usable | cs[0], .{}).eql(base.unionWith(Caps.initMany(cs[1]))));
    const uint = format.spec(c.WGPUTextureFormat_RGBA8Uint).?;
    try t.expect(!capsOf(uint, vc.VK_FORMAT_R8G8B8A8_UINT, usable, .{}).contains(.resolve));
}

test "four samples need every usage's Vulkan sample counts: float, integer, depth and stencil apart" {
    const rgba8 = format.spec(c.WGPUTextureFormat_RGBA8Unorm).?;
    const rgba8uint = format.spec(c.WGPUTextureFormat_RGBA8Uint).?;
    const d32 = format.spec(c.WGPUTextureFormat_Depth32Float).?;
    const s8 = format.spec(c.WGPUTextureFormat_Stencil8).?;
    const all: SampleCounts = .{};
    const both = Caps.initMany(&.{ .four_samples, .four_samples_sampled });
    for ([_]struct { *const format.Spec, vc.VkFormat }{ .{ rgba8, vc.VK_FORMAT_R8G8B8A8_UNORM }, .{ rgba8uint, vc.VK_FORMAT_R8G8B8A8_UINT }, .{ d32, vc.VK_FORMAT_D32_SFLOAT } }) |p| {
        try t.expect(capsOf(p[0], p[1], 0, all).supersetOf(both));
    }
    // Vulkan guarantees 4x for float, depth and stencil, not for integer formats (framebufferIntegerColorSampleCounts is 1).
    var no_int = all;
    no_int.integer_color = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(!capsOf(rgba8uint, vc.VK_FORMAT_R8G8B8A8_UINT, 0, no_int).contains(.four_samples));
    try t.expect(capsOf(rgba8uint, vc.VK_FORMAT_R8G8B8A8_UINT, 0, no_int).contains(.four_samples_sampled));
    try t.expect(capsOf(rgba8, vc.VK_FORMAT_R8G8B8A8_UNORM, 0, no_int).contains(.four_samples));
    var no_sampled_int = all;
    no_sampled_int.sampled_integer = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(capsOf(rgba8uint, vc.VK_FORMAT_R8G8B8A8_UINT, 0, no_sampled_int).contains(.four_samples));
    try t.expect(!capsOf(rgba8uint, vc.VK_FORMAT_R8G8B8A8_UINT, 0, no_sampled_int).contains(.four_samples_sampled));
    var no_color = all;
    no_color.color = vc.VK_SAMPLE_COUNT_1_BIT;
    no_color.sampled_color = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(capsOf(rgba8, vc.VK_FORMAT_R8G8B8A8_UNORM, 0, no_color).intersectWith(both).count() == 0);
    try t.expect(capsOf(d32, vc.VK_FORMAT_D32_SFLOAT, 0, no_color).supersetOf(both));
    var no_depth = all;
    no_depth.depth = vc.VK_SAMPLE_COUNT_1_BIT;
    no_depth.sampled_depth = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(capsOf(d32, vc.VK_FORMAT_D32_SFLOAT, 0, no_depth).intersectWith(both).count() == 0);
    try t.expect(capsOf(rgba8, vc.VK_FORMAT_R8G8B8A8_UNORM, 0, no_depth).supersetOf(both));
    // stencil8 on D24_UNORM_S8_UINT is a depth image too, so both counts apply
    try t.expect(capsOf(s8, vc.VK_FORMAT_D24_UNORM_S8_UINT, 0, no_depth).intersectWith(both).count() == 0);
    try t.expect(capsOf(s8, vc.VK_FORMAT_S8_UINT, 0, no_depth).supersetOf(both));
    var no_stencil = all;
    no_stencil.stencil = vc.VK_SAMPLE_COUNT_1_BIT;
    no_stencil.sampled_stencil = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(capsOf(s8, vc.VK_FORMAT_D24_UNORM_S8_UINT, 0, no_stencil).intersectWith(both).count() == 0);
    try t.expect(capsOf(d32, vc.VK_FORMAT_D32_SFLOAT, 0, no_stencil).supersetOf(both));
}

test "the sample counts of a device come from its limits and its integer color counts" {
    var limits: vc.VkPhysicalDeviceLimits = .{};
    limits.framebufferColorSampleCounts = 1;
    limits.framebufferDepthSampleCounts = 2;
    limits.framebufferStencilSampleCounts = 3;
    limits.sampledImageColorSampleCounts = 4;
    limits.sampledImageIntegerSampleCounts = 5;
    limits.sampledImageDepthSampleCounts = 6;
    limits.sampledImageStencilSampleCounts = 7;
    try t.expectEqual(SampleCounts{ .color = 1, .integer_color = 8, .depth = 2, .stencil = 3, .sampled_color = 4, .sampled_integer = 5, .sampled_depth = 6, .sampled_stencil = 7 }, SampleCounts.of(&limits, 8));
}

test "the tiers and the c4 features follow the Vulkan format features through the caps" {
    var props: Props = .{};
    var formats = formatsOf(&props, .{});
    try t.expect(format.tier1Supported(&formats, true) and format.tier2Supported(&formats));
    try t.expect(format.float32FilterableSupported(&formats) and format.float32BlendableSupported(&formats));
    try t.expect(format.bgra8StorageSupported(&formats) and format.depth32Stencil8Supported(&formats));
    // one storage format short of tier1, one read-write format short of tier2
    props.set(vc.VK_FORMAT_R8G8_SINT, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_color);
    formats = formatsOf(&props, .{});
    try t.expect(!format.tier1Supported(&formats, true));
    props = .{};
    props.set(vc.VK_FORMAT_R32G32B32A32_UINT, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_color);
    formats = formatsOf(&props, .{});
    try t.expect(format.tier1Supported(&formats, true) and !format.tier2Supported(&formats));
    // a float32 format without linear filtering, a bgra8unorm that is no storage image, a D32S8 that is not sampled
    props = .{};
    props.set(vc.VK_FORMAT_R32G32_SFLOAT, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_color | feature_blend);
    props.set(vc.VK_FORMAT_B8G8R8A8_UNORM, feature_transfer_src | feature_transfer_dst | feature_sampled);
    props.set(vc.VK_FORMAT_D32_SFLOAT_S8_UINT, feature_transfer_src | feature_transfer_dst | feature_depth_stencil);
    formats = formatsOf(&props, .{});
    try t.expect(!format.float32FilterableSupported(&formats) and format.float32BlendableSupported(&formats));
    try t.expect(!format.bgra8StorageSupported(&formats) and !format.depth32Stencil8Supported(&formats));
}

test "Props round-trips features, ignores formats no row uses, and queries every candidate" {
    var props: Props = .{};
    try t.expectEqual(@as(vc.VkFormatFeatureFlags, 0), props.get(vc.VK_FORMAT_R8G8B8_UNORM));
    props.set(vc.VK_FORMAT_R8G8B8_UNORM, 5); // nothing to set
    try t.expectEqual(@as(vc.VkFormatFeatureFlags, 0), props.get(vc.VK_FORMAT_R8G8B8_UNORM));
    props.set(vc.VK_FORMAT_R8_UNORM, 7);
    try t.expectEqual(@as(vc.VkFormatFeatureFlags, 7), props.get(vc.VK_FORMAT_R8_UNORM));

    const Fns = struct {
        vkGetPhysicalDeviceFormatProperties: ?*const fn (vc.VkPhysicalDevice, vc.VkFormat, [*c]vc.VkFormatProperties) callconv(.c) void = &answer,
        fn answer(_: vc.VkPhysicalDevice, f: vc.VkFormat, out: [*c]vc.VkFormatProperties) callconv(.c) void {
            out.* = .{ .optimalTilingFeatures = @intCast(f), .linearTilingFeatures = 1 };
        }
    };
    const fns: Fns = .{};
    const q = Props.query(&fns, null);
    try t.expectEqual(@as(vc.VkFormatFeatureFlags, @intCast(vc.VK_FORMAT_D32_SFLOAT)), q.get(vc.VK_FORMAT_D32_SFLOAT));
    try t.expectEqual(@as(vc.VkFormatFeatureFlags, @intCast(vc.VK_FORMAT_R8_UNORM)), q.get(vc.VK_FORMAT_R8_UNORM));
}
