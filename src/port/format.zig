//! The texture format table: for each WebGPU format wgz can name, the VkFormat (with the depth and stencil fallbacks), the texel
//! size, the aspects and the spec's capabilities (renderable, blendable, multisample, storage, sample type), intersected with the
//! `optimalTilingFeatures` the device reports. Pure: the device's answers come in as a `Props`.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const shader_abi = @import("shader_abi");

const vc = vk.c;
const Feature = shader_abi.Feature;
const FeatureSet = shader_abi.FeatureSet;

/// What a format may do as a storage texture.
pub const Storage = enum {
    none,
    /// Always (rgba8unorm, rgba16float, r32float, ...).
    core,
    /// With `texture-formats-tier1`.
    tier1,
    /// With `bgra8unorm-storage`.
    bgra8,
};

/// Whether a format can be blended.
pub const Blend = enum {
    no,
    yes,
    /// With `float32-blendable`.
    float32,
};

/// How a shader samples a format (the depth aspect for depth-stencil formats).
pub const Sample = enum { float, unfilterable_float, depth, sint, uint };

/// The aspects of a WebGPU format.
pub const Aspects = struct {
    color: bool = false,
    depth: bool = false,
    stencil: bool = false,
};

/// Which aspect a copy, view or attachment names (`WGPUTextureAspect` without `Undefined`).
pub const Aspect = enum { all, depth, stencil };

/// One row of the WebGPU format tables.
pub const Spec = struct {
    format: c.WGPUTextureFormat,
    name: []const u8,
    /// Bytes per texel of a color format; 0 for a depth-stencil one (see `copyTexel`).
    texel: u8,
    aspects: Aspects,
    /// Whether the format can be a render attachment, with `render_feature` when it names one. `blend` and `multisample` are
    /// what a renderable format can do.
    render: bool,
    blend: Blend,
    multisample: bool,
    storage: Storage,
    sample: Sample,
    /// The VkFormats that can back the format, best first. The first one the device supports as a usable image is taken.
    candidates: []const vc.VkFormat,
    /// The feature that must be enabled on the device to use the format, if any (a raw `adapter.Feature` name).
    feature: ?c.WGPUFeatureName = null,
    /// The feature a render attachment of the format needs, if any (`r8snorm` needs `texture-formats-tier1`).
    render_feature: ?Feature = null,

    /// Whether the format has depth or stencil.
    pub fn isDepthStencil(self: *const Spec) bool {
        return self.aspects.depth or self.aspects.stencil;
    }

    /// Whether the format can be a render attachment on a device with `features`.
    pub fn renderable(self: *const Spec, features: FeatureSet) bool {
        if (!self.render) return false;
        const f = self.render_feature orelse return true;
        return features.contains(f);
    }
};

const fmt = struct {
    const r8_unorm = vc.VK_FORMAT_R8_UNORM;
    const r8_snorm = vc.VK_FORMAT_R8_SNORM;
    const r8_uint = vc.VK_FORMAT_R8_UINT;
    const r8_sint = vc.VK_FORMAT_R8_SINT;
    const r16_unorm = vc.VK_FORMAT_R16_UNORM;
    const r16_snorm = vc.VK_FORMAT_R16_SNORM;
    const r16_uint = vc.VK_FORMAT_R16_UINT;
    const r16_sint = vc.VK_FORMAT_R16_SINT;
    const r16_sfloat = vc.VK_FORMAT_R16_SFLOAT;
    const rg8_unorm = vc.VK_FORMAT_R8G8_UNORM;
    const rg8_snorm = vc.VK_FORMAT_R8G8_SNORM;
    const rg8_uint = vc.VK_FORMAT_R8G8_UINT;
    const rg8_sint = vc.VK_FORMAT_R8G8_SINT;
    const r32_sfloat = vc.VK_FORMAT_R32_SFLOAT;
    const r32_uint = vc.VK_FORMAT_R32_UINT;
    const r32_sint = vc.VK_FORMAT_R32_SINT;
    const rg16_unorm = vc.VK_FORMAT_R16G16_UNORM;
    const rg16_snorm = vc.VK_FORMAT_R16G16_SNORM;
    const rg16_uint = vc.VK_FORMAT_R16G16_UINT;
    const rg16_sint = vc.VK_FORMAT_R16G16_SINT;
    const rg16_sfloat = vc.VK_FORMAT_R16G16_SFLOAT;
    const rgba8_unorm = vc.VK_FORMAT_R8G8B8A8_UNORM;
    const rgba8_srgb = vc.VK_FORMAT_R8G8B8A8_SRGB;
    const rgba8_snorm = vc.VK_FORMAT_R8G8B8A8_SNORM;
    const rgba8_uint = vc.VK_FORMAT_R8G8B8A8_UINT;
    const rgba8_sint = vc.VK_FORMAT_R8G8B8A8_SINT;
    const a2b10g10r10_unorm = vc.VK_FORMAT_A2B10G10R10_UNORM_PACK32;
    const a2b10g10r10_uint = vc.VK_FORMAT_A2B10G10R10_UINT_PACK32;
    const b10g11r11_ufloat = vc.VK_FORMAT_B10G11R11_UFLOAT_PACK32;
    const bgra8_unorm = vc.VK_FORMAT_B8G8R8A8_UNORM;
    const bgra8_srgb = vc.VK_FORMAT_B8G8R8A8_SRGB;
    const rg32_sfloat = vc.VK_FORMAT_R32G32_SFLOAT;
    const rgba16_unorm = vc.VK_FORMAT_R16G16B16A16_UNORM;
    const rgba16_snorm = vc.VK_FORMAT_R16G16B16A16_SNORM;
    const rgba16_uint = vc.VK_FORMAT_R16G16B16A16_UINT;
    const rgba16_sint = vc.VK_FORMAT_R16G16B16A16_SINT;
    const rgba16_sfloat = vc.VK_FORMAT_R16G16B16A16_SFLOAT;
    const rgba32_uint = vc.VK_FORMAT_R32G32B32A32_UINT;
    const rgba32_sint = vc.VK_FORMAT_R32G32B32A32_SINT;
    const rgba32_sfloat = vc.VK_FORMAT_R32G32B32A32_SFLOAT;
    const d16 = vc.VK_FORMAT_D16_UNORM;
    const x8_d24 = vc.VK_FORMAT_X8_D24_UNORM_PACK32;
    const d32 = vc.VK_FORMAT_D32_SFLOAT;
    const s8 = vc.VK_FORMAT_S8_UINT;
    const d24_s8 = vc.VK_FORMAT_D24_UNORM_S8_UINT;
    const d32_s8 = vc.VK_FORMAT_D32_SFLOAT_S8_UINT;
};

fn color(f: c.WGPUTextureFormat, name: []const u8, texel: u8, render: bool, blend: Blend, ms: bool, storage: Storage, sample: Sample, vkf: vc.VkFormat) Spec {
    return .{ .format = f, .name = name, .texel = texel, .aspects = .{ .color = true }, .render = render, .blend = blend, .multisample = ms, .storage = storage, .sample = sample, .candidates = &.{vkf} };
}

fn depthStencil(f: c.WGPUTextureFormat, name: []const u8, aspects: Aspects, cands: []const vc.VkFormat) Spec {
    return .{ .format = f, .name = name, .texel = 0, .aspects = aspects, .render = true, .blend = .no, .multisample = true, .storage = .none, .sample = .depth, .candidates = cands };
}

/// A 16-bit normalised format, which exists only with `texture-formats-tier1`: renderable, blendable, multisampled and a storage
/// texture there.
fn norm16(f: c.WGPUTextureFormat, name: []const u8, texel: u8, vkf: vc.VkFormat) Spec {
    return withFeature(color(f, name, texel, true, .yes, true, .tier1, .float, vkf), c.WGPUFeatureName_TextureFormatsTier1);
}

/// `s` as a render attachment only with `feature`.
fn renderWith(s: Spec, feature: Feature) Spec {
    var out = s;
    out.render_feature = feature;
    return out;
}

/// The WebGPU formats wgz names, with the spec's capabilities (including what `texture-formats-tier1` adds).
pub const table = [_]Spec{
    color(c.WGPUTextureFormat_R8Unorm, "r8unorm", 1, true, .yes, true, .tier1, .float, fmt.r8_unorm),
    renderWith(color(c.WGPUTextureFormat_R8Snorm, "r8snorm", 1, true, .yes, true, .tier1, .float, fmt.r8_snorm), .texture_formats_tier1),
    color(c.WGPUTextureFormat_R8Uint, "r8uint", 1, true, .no, true, .tier1, .uint, fmt.r8_uint),
    color(c.WGPUTextureFormat_R8Sint, "r8sint", 1, true, .no, true, .tier1, .sint, fmt.r8_sint),
    norm16(c.WGPUTextureFormat_R16Unorm, "r16unorm", 2, fmt.r16_unorm),
    norm16(c.WGPUTextureFormat_R16Snorm, "r16snorm", 2, fmt.r16_snorm),
    color(c.WGPUTextureFormat_R16Uint, "r16uint", 2, true, .no, true, .tier1, .uint, fmt.r16_uint),
    color(c.WGPUTextureFormat_R16Sint, "r16sint", 2, true, .no, true, .tier1, .sint, fmt.r16_sint),
    color(c.WGPUTextureFormat_R16Float, "r16float", 2, true, .yes, true, .tier1, .float, fmt.r16_sfloat),
    color(c.WGPUTextureFormat_RG8Unorm, "rg8unorm", 2, true, .yes, true, .tier1, .float, fmt.rg8_unorm),
    renderWith(color(c.WGPUTextureFormat_RG8Snorm, "rg8snorm", 2, true, .yes, true, .tier1, .float, fmt.rg8_snorm), .texture_formats_tier1),
    color(c.WGPUTextureFormat_RG8Uint, "rg8uint", 2, true, .no, true, .tier1, .uint, fmt.rg8_uint),
    color(c.WGPUTextureFormat_RG8Sint, "rg8sint", 2, true, .no, true, .tier1, .sint, fmt.rg8_sint),
    color(c.WGPUTextureFormat_R32Float, "r32float", 4, true, .float32, true, .core, .unfilterable_float, fmt.r32_sfloat),
    color(c.WGPUTextureFormat_R32Uint, "r32uint", 4, true, .no, false, .core, .uint, fmt.r32_uint),
    color(c.WGPUTextureFormat_R32Sint, "r32sint", 4, true, .no, false, .core, .sint, fmt.r32_sint),
    norm16(c.WGPUTextureFormat_RG16Unorm, "rg16unorm", 4, fmt.rg16_unorm),
    norm16(c.WGPUTextureFormat_RG16Snorm, "rg16snorm", 4, fmt.rg16_snorm),
    color(c.WGPUTextureFormat_RG16Uint, "rg16uint", 4, true, .no, true, .tier1, .uint, fmt.rg16_uint),
    color(c.WGPUTextureFormat_RG16Sint, "rg16sint", 4, true, .no, true, .tier1, .sint, fmt.rg16_sint),
    color(c.WGPUTextureFormat_RG16Float, "rg16float", 4, true, .yes, true, .tier1, .float, fmt.rg16_sfloat),
    color(c.WGPUTextureFormat_RGBA8Unorm, "rgba8unorm", 4, true, .yes, true, .core, .float, fmt.rgba8_unorm),
    color(c.WGPUTextureFormat_RGBA8UnormSrgb, "rgba8unorm-srgb", 4, true, .yes, true, .none, .float, fmt.rgba8_srgb),
    renderWith(color(c.WGPUTextureFormat_RGBA8Snorm, "rgba8snorm", 4, true, .yes, true, .core, .float, fmt.rgba8_snorm), .texture_formats_tier1),
    color(c.WGPUTextureFormat_RGBA8Uint, "rgba8uint", 4, true, .no, true, .core, .uint, fmt.rgba8_uint),
    color(c.WGPUTextureFormat_RGBA8Sint, "rgba8sint", 4, true, .no, true, .core, .sint, fmt.rgba8_sint),
    color(c.WGPUTextureFormat_BGRA8Unorm, "bgra8unorm", 4, true, .yes, true, .bgra8, .float, fmt.bgra8_unorm),
    color(c.WGPUTextureFormat_BGRA8UnormSrgb, "bgra8unorm-srgb", 4, true, .yes, true, .none, .float, fmt.bgra8_srgb),
    color(c.WGPUTextureFormat_RGB10A2Uint, "rgb10a2uint", 4, true, .no, true, .tier1, .uint, fmt.a2b10g10r10_uint),
    color(c.WGPUTextureFormat_RGB10A2Unorm, "rgb10a2unorm", 4, true, .yes, true, .tier1, .float, fmt.a2b10g10r10_unorm),
    renderWith(color(c.WGPUTextureFormat_RG11B10Ufloat, "rg11b10ufloat", 4, true, .yes, true, .tier1, .float, fmt.b10g11r11_ufloat), .rg11b10_ufloat_renderable),
    color(c.WGPUTextureFormat_RG32Float, "rg32float", 8, true, .float32, false, .core, .unfilterable_float, fmt.rg32_sfloat),
    norm16(c.WGPUTextureFormat_RGBA16Unorm, "rgba16unorm", 8, fmt.rgba16_unorm),
    norm16(c.WGPUTextureFormat_RGBA16Snorm, "rgba16snorm", 8, fmt.rgba16_snorm),
    color(c.WGPUTextureFormat_RGBA16Uint, "rgba16uint", 8, true, .no, true, .core, .uint, fmt.rgba16_uint),
    color(c.WGPUTextureFormat_RGBA16Sint, "rgba16sint", 8, true, .no, true, .core, .sint, fmt.rgba16_sint),
    color(c.WGPUTextureFormat_RGBA16Float, "rgba16float", 8, true, .yes, true, .core, .float, fmt.rgba16_sfloat),
    color(c.WGPUTextureFormat_RGBA32Uint, "rgba32uint", 16, true, .no, false, .core, .uint, fmt.rgba32_uint),
    color(c.WGPUTextureFormat_RGBA32Sint, "rgba32sint", 16, true, .no, false, .core, .sint, fmt.rgba32_sint),
    color(c.WGPUTextureFormat_RGBA32Float, "rgba32float", 16, true, .float32, false, .core, .unfilterable_float, fmt.rgba32_sfloat),
    depthStencil(c.WGPUTextureFormat_Depth16Unorm, "depth16unorm", .{ .depth = true }, &.{fmt.d16}),
    depthStencil(c.WGPUTextureFormat_Stencil8, "stencil8", .{ .stencil = true }, &.{ fmt.s8, fmt.d24_s8, fmt.d32_s8 }),
    depthStencil(c.WGPUTextureFormat_Depth24Plus, "depth24plus", .{ .depth = true }, &.{ fmt.x8_d24, fmt.d32 }),
    depthStencil(c.WGPUTextureFormat_Depth24PlusStencil8, "depth24plus-stencil8", .{ .depth = true, .stencil = true }, &.{ fmt.d24_s8, fmt.d32_s8 }),
    depthStencil(c.WGPUTextureFormat_Depth32Float, "depth32float", .{ .depth = true }, &.{fmt.d32}),
    withFeature(depthStencil(c.WGPUTextureFormat_Depth32FloatStencil8, "depth32float-stencil8", .{ .depth = true, .stencil = true }, &.{fmt.d32_s8}), c.WGPUFeatureName_Depth32FloatStencil8),
};

fn withFeature(s: Spec, feature: c.WGPUFeatureName) Spec {
    var out = s;
    out.feature = feature;
    return out;
}

/// The row for a `WGPUTextureFormat`, or null for a format the port does not know.
pub fn spec(f: c.WGPUTextureFormat) ?*const Spec {
    for (&table) |*s| {
        if (s.format == f) return s;
    }
    return null;
}

// ---------------------------------------------------------------- what the device supports

/// Every VkFormat any row can use, each once.
const candidates = blk: {
    @setEvalBranchQuota(10_000);
    var list: [64]vc.VkFormat = undefined;
    var n: usize = 0;
    for (table) |s| {
        for (s.candidates) |cand| {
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

const feature_sampled: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT;
const feature_storage: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_STORAGE_IMAGE_BIT;
const feature_filter_linear: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT;
const feature_color: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT;
const feature_blend: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BLEND_BIT;
const feature_depth_stencil: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_DEPTH_STENCIL_ATTACHMENT_BIT;
const feature_transfer_src: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT;
const feature_transfer_dst: vc.VkFormatFeatureFlags = vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT;

/// A format as this device offers it.
pub const Resolved = struct {
    spec: *const Spec,
    vk_format: vc.VkFormat,
    /// The `optimalTilingFeatures` of `vk_format`.
    features: vc.VkFormatFeatureFlags,

    /// The aspects the Vulkan image has (a `stencil8` texture on `D24_UNORM_S8_UINT` has depth too).
    pub fn imageAspects(self: Resolved) vc.VkImageAspectFlags {
        return switch (self.vk_format) {
            vc.VK_FORMAT_D16_UNORM, vc.VK_FORMAT_X8_D24_UNORM_PACK32, vc.VK_FORMAT_D32_SFLOAT => vc.VK_IMAGE_ASPECT_DEPTH_BIT,
            vc.VK_FORMAT_S8_UINT => vc.VK_IMAGE_ASPECT_STENCIL_BIT,
            vc.VK_FORMAT_D24_UNORM_S8_UINT, vc.VK_FORMAT_D32_SFLOAT_S8_UINT => vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT,
            else => vc.VK_IMAGE_ASPECT_COLOR_BIT,
        };
    }

    /// Whether a texture of the format can be a transfer source and destination, which every texture needs (zero-init and copies).
    fn usable(self: Resolved) bool {
        return self.features & (feature_transfer_src | feature_transfer_dst) == (feature_transfer_src | feature_transfer_dst);
    }
};

/// The device's version of `f`, or null when the format is unknown or the device cannot make textures of it. A depth-stencil
/// format takes the first candidate that is a depth-stencil attachment (`depth24plus` falls back from `X8_D24` to `D32`,
/// `stencil8` from `S8_UINT` to either combined format); a color format has one candidate.
pub fn resolve(f: c.WGPUTextureFormat, props: *const Props) ?Resolved {
    const s = spec(f) orelse return null;
    for (s.candidates) |cand| {
        const features = props.get(cand);
        const r: Resolved = .{ .spec = s, .vk_format = cand, .features = features };
        if (!r.usable()) continue;
        if (s.isDepthStencil() and features & feature_depth_stencil == 0) continue;
        return r;
    }
    return null;
}

/// Whether the device offers `depth32float-stencil8`: `D32_SFLOAT_S8_UINT` as a depth-stencil attachment that is sampled and copied.
pub fn depth32Stencil8Supported(props: *const Props) bool {
    const r = resolve(c.WGPUTextureFormat_Depth32FloatStencil8, props) orelse return false;
    return r.vk_format == vc.VK_FORMAT_D32_SFLOAT_S8_UINT and r.features & feature_sampled != 0;
}

/// Whether a texture of format `s` may be a storage binding on a device with `features`: the core formats always, the tier1
/// ones with `texture-formats-tier1`, `bgra8unorm` with `bgra8unorm-storage`.
pub fn storageAllowed(s: *const Spec, features: FeatureSet) bool {
    return switch (s.storage) {
        .none => false,
        .core => true,
        .tier1 => features.contains(.texture_formats_tier1),
        .bgra8 => features.contains(.bgra8_unorm_storage),
    };
}

/// The storage accesses a storage format allows (WebGPU's "Plain color formats" table; wgpu's `STORAGE_READ_WRITE` and
/// `STORAGE_WRITE_ONLY` flags).
pub const StorageAccess = enum {
    /// Read-only, write-only and read-write: `r32float`, `r32uint` and `r32sint`, and the `tier2_read_write` formats with
    /// `texture-formats-tier2`.
    all,
    /// Read-only and write-only: the other storage formats.
    read_or_write,
    /// Write-only: `bgra8unorm` with `bgra8unorm-storage`.
    write_only,
};

/// The formats `texture-formats-tier2` makes read-write storage textures.
const tier2_read_write = [_]c.WGPUTextureFormat{
    c.WGPUTextureFormat_R8Unorm,    c.WGPUTextureFormat_R8Uint,     c.WGPUTextureFormat_R8Sint,      c.WGPUTextureFormat_RGBA8Unorm,
    c.WGPUTextureFormat_RGBA8Uint,  c.WGPUTextureFormat_RGBA8Sint,  c.WGPUTextureFormat_R16Uint,     c.WGPUTextureFormat_R16Sint,
    c.WGPUTextureFormat_R16Float,   c.WGPUTextureFormat_RGBA16Uint, c.WGPUTextureFormat_RGBA16Sint,  c.WGPUTextureFormat_RGBA16Float,
    c.WGPUTextureFormat_RGBA32Uint, c.WGPUTextureFormat_RGBA32Sint, c.WGPUTextureFormat_RGBA32Float,
};

/// The accesses a storage binding of `s` allows on a device with `features` (only meaningful when `storageAllowed`).
pub fn storageAccess(s: *const Spec, features: FeatureSet) StorageAccess {
    return switch (s.format) {
        c.WGPUTextureFormat_R32Float, c.WGPUTextureFormat_R32Uint, c.WGPUTextureFormat_R32Sint => .all,
        c.WGPUTextureFormat_BGRA8Unorm => .write_only,
        else => if (features.contains(.texture_formats_tier2) and std.mem.indexOfScalar(c.WGPUTextureFormat, &tier2_read_write, s.format) != null) .all else .read_or_write,
    };
}

/// Whether the device offers `rg11b10ufloat-renderable`: `rg11b10ufloat` is a color attachment that blends.
pub fn rg11b10RenderableSupported(props: *const Props) bool {
    return allHave(&.{c.WGPUTextureFormat_RG11B10Ufloat}, props, feature_color | feature_blend);
}

/// Whether the device offers `texture-formats-tier1`, given whether it has `shaderStorageImageExtendedFormats` (which shaders
/// using most of the tier's storage formats need): `rg11b10ufloat-renderable`, every tier1 storage format a storage image, and
/// every format the tier makes renderable (the 8-bit snorm ones, and the 16-bit normalised ones, which only exist with it and
/// are then sampled with linear filtering too) a blendable color attachment. Dawn asks the same of the renderable formats, so
/// lavapipe, which blends no snorm format, has neither tier in either.
pub fn tier1Supported(props: *const Props, extended_formats: bool) bool {
    if (!extended_formats or !rg11b10RenderableSupported(props)) return false;
    for (&table) |*s| {
        var need: vc.VkFormatFeatureFlags = 0;
        if (s.storage == .tier1) need |= feature_storage;
        if (s.render_feature == Feature.texture_formats_tier1) need |= feature_color | feature_blend;
        if (s.feature == c.WGPUFeatureName_TextureFormatsTier1) need |= feature_color | feature_blend | feature_sampled | feature_filter_linear;
        if (need != 0 and !allHave(&.{s.format}, props, need)) return false;
    }
    return true;
}

/// Whether the device offers `texture-formats-tier2` once it has tier1: every format of `tier2_read_write` a storage image. Vulkan
/// reads and writes a storage image whose shader declares its format with nothing more.
pub fn tier2Supported(props: *const Props) bool {
    return allHave(&tier2_read_write, props, feature_storage);
}

/// The three 32-bit float color formats the `float32-filterable` and `float32-blendable` features are about.
const float32_formats = [_]c.WGPUTextureFormat{ c.WGPUTextureFormat_R32Float, c.WGPUTextureFormat_RG32Float, c.WGPUTextureFormat_RGBA32Float };

/// Whether every format of `list` is a usable texture on the device with all of `need` among its features.
fn allHave(list: []const c.WGPUTextureFormat, props: *const Props, need: vc.VkFormatFeatureFlags) bool {
    for (list) |f| {
        const r = resolve(f, props) orelse return false;
        if (r.features & need != need) return false;
    }
    return true;
}

/// Whether the device offers `float32-filterable`: `r32float`, `rg32float` and `rgba32float` are sampled with linear filtering.
pub fn float32FilterableSupported(props: *const Props) bool {
    return allHave(&float32_formats, props, feature_sampled | feature_filter_linear);
}

/// Whether the device offers `float32-blendable`: the same three formats are color attachments that blend.
pub fn float32BlendableSupported(props: *const Props) bool {
    return allHave(&float32_formats, props, feature_color | feature_blend);
}

/// Whether the device offers `bgra8unorm-storage`: `bgra8unorm` is a storage image.
pub fn bgra8StorageSupported(props: *const Props) bool {
    return allHave(&.{c.WGPUTextureFormat_BGRA8Unorm}, props, feature_storage);
}

/// What a texture usage needs from the device's features for `r`, as the first missing capability's name, or null when all is there.
/// `usage` is a `WGPUTextureUsage` mask.
pub fn missingForUsage(r: Resolved, usage: u64) ?[]const u8 {
    const s = r.spec;
    if (usage & c.WGPUTextureUsage_TextureBinding != 0 and r.features & feature_sampled == 0) return "sampling";
    if (usage & c.WGPUTextureUsage_StorageBinding != 0 and r.features & feature_storage == 0) return "storage binding";
    if (usage & c.WGPUTextureUsage_RenderAttachment != 0) {
        const need = if (s.isDepthStencil()) feature_depth_stencil else feature_color;
        if (r.features & need == 0) return "use as a render attachment";
    }
    return null;
}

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

/// Whether an image of `r` with `usage` can have four samples. Vulkan's "Supported Sample Counts" makes the image's counts the
/// intersection of the counts of each usage: an attachment takes `framebuffer*SampleCounts` and a sampled image
/// `sampledImage*SampleCounts`, of the color, integer, depth or stencil kind the format is. Vulkan guarantees four for every kind
/// but integer color, whose required counts are one sample only.
pub fn fourSamples(r: Resolved, usage: u64, counts: SampleCounts) bool {
    const four = vc.VK_SAMPLE_COUNT_4_BIT;
    const aspects = r.imageAspects();
    const integer = r.spec.sample == .uint or r.spec.sample == .sint;
    var need: vc.VkSampleCountFlags = four;
    if (usage & c.WGPUTextureUsage_RenderAttachment != 0) {
        if (aspects & vc.VK_IMAGE_ASPECT_COLOR_BIT != 0) need &= if (integer) counts.integer_color else counts.color;
        if (aspects & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) need &= counts.depth;
        if (aspects & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) need &= counts.stencil;
    }
    if (usage & c.WGPUTextureUsage_TextureBinding != 0) {
        if (aspects & vc.VK_IMAGE_ASPECT_COLOR_BIT != 0) need &= if (integer) counts.sampled_integer else counts.sampled_color;
        if (aspects & vc.VK_IMAGE_ASPECT_DEPTH_BIT != 0) need &= counts.sampled_depth;
        if (aspects & vc.VK_IMAGE_ASPECT_STENCIL_BIT != 0) need &= counts.sampled_stencil;
    }
    return need & four != 0;
}

/// Whether a multisampled attachment of the format resolves (averages) into a single-sampled one: the float and normalised
/// color formats, which are the blendable ones. Integer formats and `r32float` do not.
pub fn resolvable(s: *const Spec) bool {
    return s.render and s.multisample and s.blend == .yes;
}

/// Whether blending the format works on this device (the feature `float32-blendable` is the caller's to check for `.float32`).
pub fn deviceBlends(r: Resolved) bool {
    return r.features & feature_blend != 0;
}

// ---------------------------------------------------------------- copies

/// Which way a copy goes.
pub const Direction = enum { to_buffer, from_buffer };

/// The bytes per texel a buffer holds for `aspect` of `s` in a copy in `direction`, or null when the spec forbids copying that
/// aspect that way (`depth24plus` has no copyable depth, and a 32-bit depth aspect can be read but not written). `aspect` must be
/// one the format has (`aspectOf`).
pub fn copyTexel(s: *const Spec, aspect: Aspect, direction: Direction) ?u32 {
    if (s.aspects.color) return s.texel;
    switch (aspect) {
        .stencil => return 1,
        .depth => {
            return switch (s.format) {
                c.WGPUTextureFormat_Depth16Unorm => 2,
                c.WGPUTextureFormat_Depth32Float, c.WGPUTextureFormat_Depth32FloatStencil8 => if (direction == .to_buffer) 4 else null,
                else => null,
            };
        },
        .all => return null,
    }
}

/// The aspect that is the whole of format `s`: `all` for a color format or one with both depth and stencil, else its one aspect.
pub fn wholeAspect(s: *const Spec) Aspect {
    if (s.aspects.depth and !s.aspects.stencil) return .depth;
    if (s.aspects.stencil and !s.aspects.depth) return .stencil;
    return .all;
}

/// The aspect a `WGPUTextureAspect` names for format `s`: `Undefined` and `All` mean the whole format, which for a format with a
/// single aspect is that aspect (so `stencil8` with `All` is `.stencil`, and a copy of it names only the stencil plane); null
/// when the format lacks the named aspect.
pub fn aspectOf(s: *const Spec, wgpu_aspect: c.WGPUTextureAspect) ?Aspect {
    return switch (wgpu_aspect) {
        c.WGPUTextureAspect_Undefined, c.WGPUTextureAspect_All => wholeAspect(s),
        c.WGPUTextureAspect_DepthOnly => if (s.aspects.depth) .depth else null,
        c.WGPUTextureAspect_StencilOnly => if (s.aspects.stencil) .stencil else null,
        else => null,
    };
}

/// The WebGPU format of one aspect of format `s`: the depth format of a depth-stencil format, `stencil8` for its stencil, or null
/// for a color format.
pub fn aspectFormat(s: *const Spec, aspect: Aspect) ?c.WGPUTextureFormat {
    return switch (aspect) {
        .all => if (s.isDepthStencil()) null else s.format,
        .stencil => if (s.aspects.stencil) c.WGPUTextureFormat_Stencil8 else null,
        .depth => switch (s.format) {
            c.WGPUTextureFormat_Depth24PlusStencil8 => c.WGPUTextureFormat_Depth24Plus,
            c.WGPUTextureFormat_Depth32FloatStencil8 => c.WGPUTextureFormat_Depth32Float,
            else => if (s.aspects.depth) s.format else null,
        },
    };
}

/// Whether textures of formats `a` and `b` can be copied between: the same format, or the same but for sRGB.
pub fn copyCompatible(a: c.WGPUTextureFormat, b: c.WGPUTextureFormat) bool {
    if (a == b) return true;
    const pairs = [_][2]c.WGPUTextureFormat{
        .{ c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureFormat_RGBA8UnormSrgb },
        .{ c.WGPUTextureFormat_BGRA8Unorm, c.WGPUTextureFormat_BGRA8UnormSrgb },
    };
    for (pairs) |p| {
        if ((a == p[0] and b == p[1]) or (a == p[1] and b == p[0])) return true;
    }
    return false;
}

/// The Vulkan aspect mask of `aspect` on the image of `r`. `all` is every aspect the image has; a copy of a color or
/// single-aspect format uses it too.
pub fn vkAspectMask(r: Resolved, aspect: Aspect) vc.VkImageAspectFlags {
    return switch (aspect) {
        .all => r.imageAspects(),
        .depth => vc.VK_IMAGE_ASPECT_DEPTH_BIT,
        .stencil => vc.VK_IMAGE_ASPECT_STENCIL_BIT,
    };
}

// ---------------------------------------------------------------- tests

const t = std.testing;

/// One row of the WebGPU specification's tables, written out as text so the table is checked against the spec and not against
/// itself: `name texel render blend multisample storage sample [needs]`. `render` is `yes`, `no` or the feature a render
/// attachment needs; `needs` is the feature the format itself needs.
const spec_rows = [_][]const u8{
    "r8unorm 1 yes yes yes tier1 float",
    "r8snorm 1 texture_formats_tier1 yes yes tier1 float",
    "r8uint 1 yes no yes tier1 uint",
    "r8sint 1 yes no yes tier1 sint",
    "r16unorm 2 yes yes yes tier1 float texture_formats_tier1",
    "r16snorm 2 yes yes yes tier1 float texture_formats_tier1",
    "r16uint 2 yes no yes tier1 uint",
    "r16sint 2 yes no yes tier1 sint",
    "r16float 2 yes yes yes tier1 float",
    "rg8unorm 2 yes yes yes tier1 float",
    "rg8snorm 2 texture_formats_tier1 yes yes tier1 float",
    "rg8uint 2 yes no yes tier1 uint",
    "rg8sint 2 yes no yes tier1 sint",
    "r32float 4 yes float32 yes core unfilterable_float",
    "r32uint 4 yes no no core uint",
    "r32sint 4 yes no no core sint",
    "rg16unorm 4 yes yes yes tier1 float texture_formats_tier1",
    "rg16snorm 4 yes yes yes tier1 float texture_formats_tier1",
    "rg16uint 4 yes no yes tier1 uint",
    "rg16sint 4 yes no yes tier1 sint",
    "rg16float 4 yes yes yes tier1 float",
    "rgba8unorm 4 yes yes yes core float",
    "rgba8unorm-srgb 4 yes yes yes none float",
    "rgba8snorm 4 texture_formats_tier1 yes yes core float",
    "rgba8uint 4 yes no yes core uint",
    "rgba8sint 4 yes no yes core sint",
    "bgra8unorm 4 yes yes yes bgra8 float",
    "bgra8unorm-srgb 4 yes yes yes none float",
    "rgb10a2uint 4 yes no yes tier1 uint",
    "rgb10a2unorm 4 yes yes yes tier1 float",
    "rg11b10ufloat 4 rg11b10_ufloat_renderable yes yes tier1 float",
    "rg32float 8 yes float32 no core unfilterable_float",
    "rgba16unorm 8 yes yes yes tier1 float texture_formats_tier1",
    "rgba16snorm 8 yes yes yes tier1 float texture_formats_tier1",
    "rgba16uint 8 yes no yes core uint",
    "rgba16sint 8 yes no yes core sint",
    "rgba16float 8 yes yes yes core float",
    "rgba32uint 16 yes no no core uint",
    "rgba32sint 16 yes no no core sint",
    "rgba32float 16 yes float32 no core unfilterable_float",
    "depth16unorm 0 yes no yes none depth",
    "stencil8 0 yes no yes none depth",
    "depth24plus 0 yes no yes none depth",
    "depth24plus-stencil8 0 yes no yes none depth",
    "depth32float 0 yes no yes none depth",
    "depth32float-stencil8 0 yes no yes none depth depth32_float_stencil8",
};

fn yn(b: bool) []const u8 {
    return if (b) "yes" else "no";
}

test "the table matches the spec's format tables row for row" {
    try t.expectEqual(spec_rows.len, table.len);
    for (table, spec_rows) |s, row| {
        var buf: [128]u8 = undefined;
        const render = if (s.render_feature) |f| @tagName(f) else yn(s.render);
        const blend = if (s.blend == .no) "no" else if (s.blend == .yes) "yes" else "float32";
        var got = try std.fmt.bufPrint(&buf, "{s} {d} {s} {s} {s} {t} {t}", .{ s.name, s.texel, render, blend, yn(s.multisample), s.storage, s.sample });
        var with: [160]u8 = undefined;
        if (s.feature) |f| got = try std.fmt.bufPrint(&with, "{s} {t}", .{ got, Feature.fromValue(f).? });
        try t.expectEqualStrings(row, got);
    }
}

test "every format has its aspects" {
    for (table) |s| try t.expect(s.aspects.color != (s.aspects.depth or s.aspects.stencil));
    try t.expect(spec(c.WGPUTextureFormat_Depth24PlusStencil8).?.aspects.stencil);
    try t.expect(!spec(c.WGPUTextureFormat_Depth32Float).?.aspects.stencil);
    try t.expect(spec(c.WGPUTextureFormat_Stencil8).?.aspects.stencil);
    try t.expect(!spec(c.WGPUTextureFormat_Stencil8).?.aspects.depth);
}

test "unknown formats resolve to nothing" {
    const props: Props = .{};
    try t.expect(spec(c.WGPUTextureFormat_Undefined) == null);
    try t.expect(spec(c.WGPUTextureFormat_BC1RGBAUnorm) == null);
    try t.expect(resolve(c.WGPUTextureFormat_BC7RGBAUnorm, &props) == null);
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
        const r = resolve(cs[0], &props).?;
        try t.expectEqual(cs[1], r.vk_format);
        try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_COLOR_BIT), r.imageAspects());
    }
}

test "depth24plus falls back from X8_D24 to D32 when X8_D24 is not a depth attachment" {
    var props: Props = .{};
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_X8_D24_UNORM_PACK32), resolve(c.WGPUTextureFormat_Depth24Plus, &props).?.vk_format);
    props.set(vc.VK_FORMAT_X8_D24_UNORM_PACK32, feature_sampled | feature_transfer_src | feature_transfer_dst);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT), resolve(c.WGPUTextureFormat_Depth24Plus, &props).?.vk_format);
    props.set(vc.VK_FORMAT_D32_SFLOAT, 0);
    try t.expect(resolve(c.WGPUTextureFormat_Depth24Plus, &props) == null);
}

test "depth24plus-stencil8 falls back from D24S8 to D32S8" {
    var props: Props = .{};
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), resolve(c.WGPUTextureFormat_Depth24PlusStencil8, &props).?.vk_format);
    props.set(vc.VK_FORMAT_D24_UNORM_S8_UINT, 0);
    const r = resolve(c.WGPUTextureFormat_Depth24PlusStencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), r.vk_format);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT), r.imageAspects());
}

test "stencil8 uses S8_UINT, else either combined format (Arc has no S8_UINT)" {
    var props: Props = .{};
    const first = resolve(c.WGPUTextureFormat_Stencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_S8_UINT), first.vk_format);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), first.imageAspects());
    props.set(vc.VK_FORMAT_S8_UINT, 0);
    const second = resolve(c.WGPUTextureFormat_Stencil8, &props).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), second.vk_format);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT | vc.VK_IMAGE_ASPECT_STENCIL_BIT), second.imageAspects());
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), vkAspectMask(second, .stencil));
    props.set(vc.VK_FORMAT_D24_UNORM_S8_UINT, 0);
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D32_SFLOAT_S8_UINT), resolve(c.WGPUTextureFormat_Stencil8, &props).?.vk_format);
}

test "a format the device cannot copy to and from is no format" {
    var props: Props = .{};
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, feature_sampled | feature_color | feature_transfer_src);
    try t.expect(resolve(c.WGPUTextureFormat_RGBA8Unorm, &props) == null);
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, feature_sampled | feature_color | feature_transfer_src | feature_transfer_dst);
    try t.expect(resolve(c.WGPUTextureFormat_RGBA8Unorm, &props) != null);
}

test "storage bindings: the core formats, bgra8unorm and the tier1 ones with their features" {
    const none: FeatureSet = .empty;
    const bgra8: FeatureSet = .initOne(.bgra8_unorm_storage);
    const tier1: FeatureSet = .initOne(.texture_formats_tier1);
    try t.expect(storageAllowed(spec(c.WGPUTextureFormat_R32Float).?, none));
    try t.expect(storageAllowed(spec(c.WGPUTextureFormat_RGBA8Unorm).?, none));
    try t.expect(!storageAllowed(spec(c.WGPUTextureFormat_BGRA8Unorm).?, none));
    try t.expect(storageAllowed(spec(c.WGPUTextureFormat_BGRA8Unorm).?, bgra8));
    try t.expect(!storageAllowed(spec(c.WGPUTextureFormat_R8Unorm).?, bgra8));
    try t.expect(storageAllowed(spec(c.WGPUTextureFormat_R8Unorm).?, tier1));
    try t.expect(storageAllowed(spec(c.WGPUTextureFormat_RG11B10Ufloat).?, tier1));
    try t.expect(!storageAllowed(spec(c.WGPUTextureFormat_RGBA8UnormSrgb).?, tier1));
    try t.expect(!storageAllowed(spec(c.WGPUTextureFormat_Depth32Float).?, tier1));
}

test "storage access: read-write for r32 always, for the tier2 formats with texture-formats-tier2" {
    const tier1: FeatureSet = .initOne(.texture_formats_tier1);
    const tier2: FeatureSet = .initMany(&.{ .texture_formats_tier1, .texture_formats_tier2 });
    try t.expectEqual(StorageAccess.all, storageAccess(spec(c.WGPUTextureFormat_R32Uint).?, .empty));
    try t.expectEqual(StorageAccess.write_only, storageAccess(spec(c.WGPUTextureFormat_BGRA8Unorm).?, tier2));
    for ([_]c.WGPUTextureFormat{ c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureFormat_R8Unorm, c.WGPUTextureFormat_RGBA32Float }) |f| {
        try t.expectEqual(StorageAccess.read_or_write, storageAccess(spec(f).?, tier1));
        try t.expectEqual(StorageAccess.all, storageAccess(spec(f).?, tier2));
    }
    // tier2 is no read-write for the formats it does not list
    try t.expectEqual(StorageAccess.read_or_write, storageAccess(spec(c.WGPUTextureFormat_RG8Unorm).?, tier2));
}

test "render attachments: r8snorm and rg11b10ufloat need their features" {
    try t.expect(!spec(c.WGPUTextureFormat_R8Snorm).?.renderable(.empty));
    try t.expect(spec(c.WGPUTextureFormat_R8Snorm).?.renderable(.initOne(.texture_formats_tier1)));
    try t.expect(!spec(c.WGPUTextureFormat_RG11B10Ufloat).?.renderable(.initOne(.texture_formats_tier1)));
    try t.expect(spec(c.WGPUTextureFormat_RG11B10Ufloat).?.renderable(.initOne(.rg11b10_ufloat_renderable)));
    try t.expect(spec(c.WGPUTextureFormat_R16Unorm).?.renderable(.empty)); // the format itself needs tier1
    try t.expect(spec(c.WGPUTextureFormat_R32Float).?.renderable(.empty));
    try t.expect(!spec(c.WGPUTextureFormat_R8Snorm).?.renderable(.initOne(.rg11b10_ufloat_renderable)));
}

test "the tiers need every format they name to have the Vulkan capability, and tier1 needs extended storage formats" {
    var props: Props = .{};
    try t.expect(rg11b10RenderableSupported(&props));
    try t.expect(tier1Supported(&props, true));
    try t.expect(tier2Supported(&props));
    try t.expect(!tier1Supported(&props, false));
    // one storage format short
    props.set(vc.VK_FORMAT_R8G8_SINT, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_color);
    try t.expect(!tier1Supported(&props, true));
    props = .{};
    // a format the tier makes renderable that does not blend
    props.set(vc.VK_FORMAT_R16_UNORM, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_filter_linear | feature_color | feature_storage);
    try t.expect(!tier1Supported(&props, true));
    props = .{};
    // rg11b10ufloat that does not render, which the tier implies
    props.set(vc.VK_FORMAT_B10G11R11_UFLOAT_PACK32, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_storage);
    try t.expect(!rg11b10RenderableSupported(&props));
    try t.expect(!tier1Supported(&props, true));
    props = .{};
    props.set(vc.VK_FORMAT_R32G32B32A32_UINT, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_color);
    try t.expect(!tier2Supported(&props));
}

test "the c4 features need every format they name to have the Vulkan capability, and a usable image" {
    var props: Props = .{};
    props.set(vc.VK_FORMAT_R32_SFLOAT, feature_sampled | feature_filter_linear | feature_color | feature_blend | feature_transfer_src | feature_transfer_dst);
    props.set(vc.VK_FORMAT_R32G32_SFLOAT, feature_sampled | feature_filter_linear | feature_color | feature_blend | feature_transfer_src | feature_transfer_dst);
    props.set(vc.VK_FORMAT_R32G32B32A32_SFLOAT, feature_sampled | feature_filter_linear | feature_color | feature_blend | feature_transfer_src | feature_transfer_dst);
    try t.expect(float32FilterableSupported(&props));
    try t.expect(float32BlendableSupported(&props));
    // one format short of linear filtering, or of blending, is no feature (lavapipe and the Arc measure both ways)
    props.set(vc.VK_FORMAT_R32G32_SFLOAT, feature_sampled | feature_color | feature_transfer_src | feature_transfer_dst);
    try t.expect(!float32FilterableSupported(&props));
    try t.expect(!float32BlendableSupported(&props));
    props.set(vc.VK_FORMAT_R32G32_SFLOAT, feature_sampled | feature_filter_linear | feature_color | feature_blend);
    try t.expect(!float32FilterableSupported(&props)); // not usable: no transfer bits
    var none: Props = .{};
    for ([_]vc.VkFormat{ vc.VK_FORMAT_R32_SFLOAT, vc.VK_FORMAT_R32G32_SFLOAT, vc.VK_FORMAT_R32G32B32A32_SFLOAT }) |f| none.set(f, 0);
    try t.expect(!float32BlendableSupported(&none));
    try t.expect(bgra8StorageSupported(&.{}));
    none.set(vc.VK_FORMAT_B8G8R8A8_UNORM, feature_transfer_src | feature_transfer_dst | feature_storage);
    try t.expect(bgra8StorageSupported(&none));
    none.set(vc.VK_FORMAT_B8G8R8A8_UNORM, feature_transfer_src | feature_transfer_dst | feature_sampled);
    try t.expect(!bgra8StorageSupported(&none));
}

test "a depth-stencil format that is no depth-stencil attachment is no format" {
    var props: Props = .{};
    props.set(vc.VK_FORMAT_D16_UNORM, feature_sampled | feature_transfer_src | feature_transfer_dst);
    try t.expect(resolve(c.WGPUTextureFormat_Depth16Unorm, &props) == null);
}

test "usage checks name the missing capability" {
    var props: Props = .{};
    props.set(vc.VK_FORMAT_R32G32B32A32_SFLOAT, feature_transfer_src | feature_transfer_dst | feature_color);
    const r = resolve(c.WGPUTextureFormat_RGBA32Float, &props).?;
    try t.expectEqualStrings("sampling", missingForUsage(r, c.WGPUTextureUsage_TextureBinding).?);
    try t.expectEqualStrings("storage binding", missingForUsage(r, c.WGPUTextureUsage_StorageBinding).?);
    try t.expect(missingForUsage(r, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopySrc) == null);
    try t.expect(!deviceBlends(r));
    props.set(vc.VK_FORMAT_D32_SFLOAT, feature_transfer_src | feature_transfer_dst | feature_depth_stencil);
    const d = resolve(c.WGPUTextureFormat_Depth32Float, &props).?;
    try t.expect(missingForUsage(d, c.WGPUTextureUsage_RenderAttachment) == null);
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, feature_transfer_src | feature_transfer_dst | feature_sampled | feature_blend);
    const rgba = resolve(c.WGPUTextureFormat_RGBA8Unorm, &props).?;
    try t.expectEqualStrings("use as a render attachment", missingForUsage(rgba, c.WGPUTextureUsage_RenderAttachment).?);
    try t.expect(deviceBlends(rgba));
}

test "four samples need every usage's Vulkan sample counts: float, integer, depth and stencil apart" {
    const props: Props = .{};
    const attach = c.WGPUTextureUsage_RenderAttachment;
    const sampled = c.WGPUTextureUsage_TextureBinding;
    const rgba8 = resolve(c.WGPUTextureFormat_RGBA8Unorm, &props).?;
    const rgba8uint = resolve(c.WGPUTextureFormat_RGBA8Uint, &props).?;
    const d32 = resolve(c.WGPUTextureFormat_Depth32Float, &props).?;
    const all: SampleCounts = .{};
    try t.expect(fourSamples(rgba8, attach | sampled, all) and fourSamples(rgba8uint, attach | sampled, all) and fourSamples(d32, attach | sampled, all));
    // Vulkan guarantees 4x for float, depth and stencil, not for integer formats (framebufferIntegerColorSampleCounts is 1).
    var no_int = all;
    no_int.integer_color = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(!fourSamples(rgba8uint, attach, no_int));
    try t.expect(fourSamples(rgba8, attach, no_int));
    var no_sampled_int = all;
    no_sampled_int.sampled_integer = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(fourSamples(rgba8uint, attach, no_sampled_int));
    try t.expect(!fourSamples(rgba8uint, attach | sampled, no_sampled_int));
    var no_depth = all;
    no_depth.depth = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(!fourSamples(d32, attach, no_depth));
    try t.expect(fourSamples(rgba8, attach, no_depth));
    // stencil8 on D24_UNORM_S8_UINT is a depth image too, so both counts apply
    var no_s8: Props = .{};
    no_s8.set(vc.VK_FORMAT_S8_UINT, 0);
    const s8 = resolve(c.WGPUTextureFormat_Stencil8, &no_s8).?;
    try t.expectEqual(@as(vc.VkFormat, vc.VK_FORMAT_D24_UNORM_S8_UINT), s8.vk_format);
    try t.expect(!fourSamples(s8, attach, no_depth));
    var no_stencil = all;
    no_stencil.sampled_stencil = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expect(fourSamples(s8, attach, no_stencil));
    try t.expect(!fourSamples(s8, attach | sampled, no_stencil));
}

test "copy texel sizes follow the spec's footprints and directions" {
    const rgba = spec(c.WGPUTextureFormat_RGBA8Unorm).?;
    try t.expectEqual(@as(?u32, 4), copyTexel(rgba, .all, .from_buffer));
    try t.expectEqual(@as(?u32, 16), copyTexel(spec(c.WGPUTextureFormat_RGBA32Float).?, .all, .to_buffer));
    const d16 = spec(c.WGPUTextureFormat_Depth16Unorm).?;
    try t.expectEqual(@as(?u32, 2), copyTexel(d16, .depth, .from_buffer));
    const d32 = spec(c.WGPUTextureFormat_Depth32Float).?;
    try t.expectEqual(@as(?u32, 4), copyTexel(d32, .depth, .to_buffer));
    try t.expectEqual(@as(?u32, null), copyTexel(d32, .depth, .from_buffer));
    try t.expectEqual(@as(?u32, null), copyTexel(spec(c.WGPUTextureFormat_Depth24Plus).?, .depth, .to_buffer));
    const d24s8 = spec(c.WGPUTextureFormat_Depth24PlusStencil8).?;
    try t.expectEqual(@as(?u32, null), copyTexel(d24s8, .depth, .to_buffer));
    try t.expectEqual(@as(?u32, 1), copyTexel(d24s8, .stencil, .from_buffer));
    try t.expectEqual(@as(?u32, 1), copyTexel(spec(c.WGPUTextureFormat_Stencil8).?, .stencil, .to_buffer));
    try t.expectEqual(@as(?u32, null), copyTexel(d24s8, .all, .to_buffer));
}

test "aspects: undefined and all mean every aspect, depth and stencil need the format to have them" {
    const rgba = spec(c.WGPUTextureFormat_RGBA8Unorm).?;
    try t.expectEqual(@as(?Aspect, .all), aspectOf(rgba, c.WGPUTextureAspect_Undefined));
    try t.expectEqual(@as(?Aspect, .all), aspectOf(rgba, c.WGPUTextureAspect_All));
    try t.expectEqual(@as(?Aspect, null), aspectOf(rgba, c.WGPUTextureAspect_DepthOnly));
    try t.expectEqual(@as(?Aspect, null), aspectOf(rgba, c.WGPUTextureAspect_StencilOnly));
    try t.expectEqual(@as(?Aspect, null), aspectOf(rgba, 77));
    const d24s8 = spec(c.WGPUTextureFormat_Depth24PlusStencil8).?;
    try t.expectEqual(@as(?Aspect, .depth), aspectOf(d24s8, c.WGPUTextureAspect_DepthOnly));
    try t.expectEqual(@as(?Aspect, .stencil), aspectOf(d24s8, c.WGPUTextureAspect_StencilOnly));
    try t.expectEqual(@as(?Aspect, null), aspectOf(spec(c.WGPUTextureFormat_Depth32Float).?, c.WGPUTextureAspect_StencilOnly));
    // a format with one aspect: All is that aspect
    try t.expectEqual(@as(?Aspect, .depth), aspectOf(spec(c.WGPUTextureFormat_Depth32Float).?, c.WGPUTextureAspect_All));
    try t.expectEqual(@as(?Aspect, .depth), aspectOf(spec(c.WGPUTextureFormat_Depth16Unorm).?, c.WGPUTextureAspect_Undefined));
    try t.expectEqual(@as(?Aspect, .depth), aspectOf(spec(c.WGPUTextureFormat_Depth24Plus).?, c.WGPUTextureAspect_All));
    try t.expectEqual(@as(?Aspect, .stencil), aspectOf(spec(c.WGPUTextureFormat_Stencil8).?, c.WGPUTextureAspect_All));
    try t.expectEqual(Aspect.all, wholeAspect(d24s8));
}

test "the format of one aspect, and which formats copy between each other" {
    const d24s8 = spec(c.WGPUTextureFormat_Depth24PlusStencil8).?;
    const d32s8 = spec(c.WGPUTextureFormat_Depth32FloatStencil8).?;
    try t.expectEqual(@as(?c.WGPUTextureFormat, c.WGPUTextureFormat_Depth24Plus), aspectFormat(d24s8, .depth));
    try t.expectEqual(@as(?c.WGPUTextureFormat, c.WGPUTextureFormat_Depth32Float), aspectFormat(d32s8, .depth));
    try t.expectEqual(@as(?c.WGPUTextureFormat, c.WGPUTextureFormat_Stencil8), aspectFormat(d24s8, .stencil));
    try t.expectEqual(@as(?c.WGPUTextureFormat, c.WGPUTextureFormat_Depth16Unorm), aspectFormat(spec(c.WGPUTextureFormat_Depth16Unorm).?, .depth));
    try t.expectEqual(@as(?c.WGPUTextureFormat, null), aspectFormat(spec(c.WGPUTextureFormat_Depth16Unorm).?, .stencil));
    try t.expectEqual(@as(?c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA8Unorm), aspectFormat(spec(c.WGPUTextureFormat_RGBA8Unorm).?, .all));
    try t.expectEqual(@as(?c.WGPUTextureFormat, null), aspectFormat(d24s8, .all));
    try t.expect(copyCompatible(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureFormat_RGBA8UnormSrgb));
    try t.expect(copyCompatible(c.WGPUTextureFormat_BGRA8UnormSrgb, c.WGPUTextureFormat_BGRA8Unorm));
    try t.expect(copyCompatible(c.WGPUTextureFormat_R8Unorm, c.WGPUTextureFormat_R8Unorm));
    try t.expect(!copyCompatible(c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureFormat_BGRA8Unorm));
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
