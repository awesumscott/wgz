//! The texture format table: for each WebGPU format wgz can name, the texel size, the aspects and the spec's capabilities
//! (renderable, blendable, multisample, storage, sample type), and what a device offers of it: the backend's format and a neutral
//! set of capabilities (`Formats`, which a backend fills per adapter, `vulkan/format.zig`). Pure.
const std = @import("std");
const c = @import("c");
const shader_abi = @import("shader_abi");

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

fn color(f: c.WGPUTextureFormat, name: []const u8, texel: u8, render: bool, blend: Blend, ms: bool, storage: Storage, sample: Sample) Spec {
    return .{ .format = f, .name = name, .texel = texel, .aspects = .{ .color = true }, .render = render, .blend = blend, .multisample = ms, .storage = storage, .sample = sample };
}

fn depthStencil(f: c.WGPUTextureFormat, name: []const u8, aspects: Aspects) Spec {
    return .{ .format = f, .name = name, .texel = 0, .aspects = aspects, .render = true, .blend = .no, .multisample = true, .storage = .none, .sample = .depth };
}

/// A 16-bit normalised format, which exists only with `texture-formats-tier1`: renderable, blendable, multisampled and a storage
/// texture there.
fn norm16(f: c.WGPUTextureFormat, name: []const u8, texel: u8) Spec {
    return withFeature(color(f, name, texel, true, .yes, true, .tier1, .float), c.WGPUFeatureName_TextureFormatsTier1);
}

/// `s` as a render attachment only with `feature`.
fn renderWith(s: Spec, feature: Feature) Spec {
    var out = s;
    out.render_feature = feature;
    return out;
}

/// The WebGPU formats wgz names, with the spec's capabilities (including what `texture-formats-tier1` adds).
pub const table = [_]Spec{
    color(c.WGPUTextureFormat_R8Unorm, "r8unorm", 1, true, .yes, true, .tier1, .float),
    renderWith(color(c.WGPUTextureFormat_R8Snorm, "r8snorm", 1, true, .yes, true, .tier1, .float), .texture_formats_tier1),
    color(c.WGPUTextureFormat_R8Uint, "r8uint", 1, true, .no, true, .tier1, .uint),
    color(c.WGPUTextureFormat_R8Sint, "r8sint", 1, true, .no, true, .tier1, .sint),
    norm16(c.WGPUTextureFormat_R16Unorm, "r16unorm", 2),
    norm16(c.WGPUTextureFormat_R16Snorm, "r16snorm", 2),
    color(c.WGPUTextureFormat_R16Uint, "r16uint", 2, true, .no, true, .tier1, .uint),
    color(c.WGPUTextureFormat_R16Sint, "r16sint", 2, true, .no, true, .tier1, .sint),
    color(c.WGPUTextureFormat_R16Float, "r16float", 2, true, .yes, true, .tier1, .float),
    color(c.WGPUTextureFormat_RG8Unorm, "rg8unorm", 2, true, .yes, true, .tier1, .float),
    renderWith(color(c.WGPUTextureFormat_RG8Snorm, "rg8snorm", 2, true, .yes, true, .tier1, .float), .texture_formats_tier1),
    color(c.WGPUTextureFormat_RG8Uint, "rg8uint", 2, true, .no, true, .tier1, .uint),
    color(c.WGPUTextureFormat_RG8Sint, "rg8sint", 2, true, .no, true, .tier1, .sint),
    color(c.WGPUTextureFormat_R32Float, "r32float", 4, true, .float32, true, .core, .unfilterable_float),
    color(c.WGPUTextureFormat_R32Uint, "r32uint", 4, true, .no, false, .core, .uint),
    color(c.WGPUTextureFormat_R32Sint, "r32sint", 4, true, .no, false, .core, .sint),
    norm16(c.WGPUTextureFormat_RG16Unorm, "rg16unorm", 4),
    norm16(c.WGPUTextureFormat_RG16Snorm, "rg16snorm", 4),
    color(c.WGPUTextureFormat_RG16Uint, "rg16uint", 4, true, .no, true, .tier1, .uint),
    color(c.WGPUTextureFormat_RG16Sint, "rg16sint", 4, true, .no, true, .tier1, .sint),
    color(c.WGPUTextureFormat_RG16Float, "rg16float", 4, true, .yes, true, .tier1, .float),
    color(c.WGPUTextureFormat_RGBA8Unorm, "rgba8unorm", 4, true, .yes, true, .core, .float),
    color(c.WGPUTextureFormat_RGBA8UnormSrgb, "rgba8unorm-srgb", 4, true, .yes, true, .none, .float),
    renderWith(color(c.WGPUTextureFormat_RGBA8Snorm, "rgba8snorm", 4, true, .yes, true, .core, .float), .texture_formats_tier1),
    color(c.WGPUTextureFormat_RGBA8Uint, "rgba8uint", 4, true, .no, true, .core, .uint),
    color(c.WGPUTextureFormat_RGBA8Sint, "rgba8sint", 4, true, .no, true, .core, .sint),
    color(c.WGPUTextureFormat_BGRA8Unorm, "bgra8unorm", 4, true, .yes, true, .bgra8, .float),
    color(c.WGPUTextureFormat_BGRA8UnormSrgb, "bgra8unorm-srgb", 4, true, .yes, true, .none, .float),
    color(c.WGPUTextureFormat_RGB10A2Uint, "rgb10a2uint", 4, true, .no, true, .tier1, .uint),
    color(c.WGPUTextureFormat_RGB10A2Unorm, "rgb10a2unorm", 4, true, .yes, true, .tier1, .float),
    renderWith(color(c.WGPUTextureFormat_RG11B10Ufloat, "rg11b10ufloat", 4, true, .yes, true, .tier1, .float), .rg11b10_ufloat_renderable),
    color(c.WGPUTextureFormat_RG32Float, "rg32float", 8, true, .float32, false, .core, .unfilterable_float),
    norm16(c.WGPUTextureFormat_RGBA16Unorm, "rgba16unorm", 8),
    norm16(c.WGPUTextureFormat_RGBA16Snorm, "rgba16snorm", 8),
    color(c.WGPUTextureFormat_RGBA16Uint, "rgba16uint", 8, true, .no, true, .core, .uint),
    color(c.WGPUTextureFormat_RGBA16Sint, "rgba16sint", 8, true, .no, true, .core, .sint),
    color(c.WGPUTextureFormat_RGBA16Float, "rgba16float", 8, true, .yes, true, .core, .float),
    color(c.WGPUTextureFormat_RGBA32Uint, "rgba32uint", 16, true, .no, false, .core, .uint),
    color(c.WGPUTextureFormat_RGBA32Sint, "rgba32sint", 16, true, .no, false, .core, .sint),
    color(c.WGPUTextureFormat_RGBA32Float, "rgba32float", 16, true, .float32, false, .core, .unfilterable_float),
    depthStencil(c.WGPUTextureFormat_Depth16Unorm, "depth16unorm", .{ .depth = true }),
    depthStencil(c.WGPUTextureFormat_Stencil8, "stencil8", .{ .stencil = true }),
    depthStencil(c.WGPUTextureFormat_Depth24Plus, "depth24plus", .{ .depth = true }),
    depthStencil(c.WGPUTextureFormat_Depth24PlusStencil8, "depth24plus-stencil8", .{ .depth = true, .stencil = true }),
    depthStencil(c.WGPUTextureFormat_Depth32Float, "depth32float", .{ .depth = true }),
    withFeature(depthStencil(c.WGPUTextureFormat_Depth32FloatStencil8, "depth32float-stencil8", .{ .depth = true, .stencil = true }), c.WGPUFeatureName_Depth32FloatStencil8),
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

/// What a device can do with a format, in no backend's terms.
pub const Cap = enum {
    /// A sampled texture.
    sampled,
    /// Sampled with linear filtering.
    filter_linear,
    color_attachment,
    /// A color attachment that blends.
    blend,
    depth_stencil_attachment,
    /// Four samples as a render attachment.
    four_samples,
    /// Four samples as a sampled texture.
    four_samples_sampled,
    /// A multisampled attachment that resolves (averages) into a single-sampled one.
    resolve,
    /// A write-only storage texture.
    storage_write,
    /// A read-write storage texture.
    storage_read_write,
};

/// A set of `Cap`.
pub const Caps = std.EnumSet(Cap);

/// A format as a device offers it: the backend's format (Vulkan's `VkFormat`) and what the device can do with it.
pub const Native = struct {
    native: u32,
    caps: Caps,
};

/// What a device offers of each format of `table`, which its backend fills once per adapter.
pub const Formats = struct {
    /// Per row of `table`, null when the device cannot make textures of the format.
    entries: [table.len]?Native,

    /// No format at all.
    pub const none: Formats = .{ .entries = @splat(null) };

    /// Every format with every capability the spec allows it (the resolve one only where the spec lets it resolve), on native
    /// format 0: what tests of the core rules start from.
    pub const all: Formats = blk: {
        var f: Formats = .none;
        for (table, &f.entries) |s, *e| {
            var caps: Caps = .full;
            if (!resolvable(&s)) caps.remove(.resolve);
            e.* = .{ .native = 0, .caps = caps };
        }
        break :blk f;
    };

    /// Sets what the device offers of `f` (a test hook; a no-op for a format the table does not have).
    pub fn set(self: *Formats, f: c.WGPUTextureFormat, n: ?Native) void {
        for (table, &self.entries) |s, *e| {
            if (s.format == f) e.* = n;
        }
    }

    /// Takes `caps` away from `f` (a test hook; a no-op for a format the device does not offer).
    pub fn without(self: *Formats, f: c.WGPUTextureFormat, caps: Caps) void {
        for (table, &self.entries) |s, *e| {
            if (s.format != f) continue;
            if (e.*) |*n| n.caps = n.caps.differenceWith(caps);
        }
    }
};

/// A format as this device offers it.
pub const Resolved = struct {
    spec: *const Spec,
    /// The backend's format (`vulkan/format.zig`, `vkFormat`).
    native: u32,
    caps: Caps,
};

/// The device's version of `f`, or null when the format is unknown or the device cannot make textures of it.
pub fn resolve(f: c.WGPUTextureFormat, formats: *const Formats) ?Resolved {
    for (&table, formats.entries) |*s, e| {
        if (s.format != f) continue;
        const n = e orelse return null;
        return .{ .spec = s, .native = n.native, .caps = n.caps };
    }
    return null;
}

/// Whether the device offers `depth32float-stencil8`: a `depth32float-stencil8` texture that is sampled.
pub fn depth32Stencil8Supported(formats: *const Formats) bool {
    return allHave(&.{c.WGPUTextureFormat_Depth32FloatStencil8}, formats, .initOne(.sampled));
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
pub fn rg11b10RenderableSupported(formats: *const Formats) bool {
    return allHave(&.{c.WGPUTextureFormat_RG11B10Ufloat}, formats, .initMany(&.{ .color_attachment, .blend }));
}

/// Whether the device offers `texture-formats-tier1`, given whether its shaders can use most of the tier's storage formats
/// (`extended_formats`, Vulkan's `shaderStorageImageExtendedFormats`): `rg11b10ufloat-renderable`, every tier1 storage format a
/// storage texture, and every format the tier makes renderable (the 8-bit snorm ones, and the 16-bit normalised ones, which only
/// exist with it and are then sampled with linear filtering too) a blendable color attachment. Dawn asks the same of the
/// renderable formats, so lavapipe, which blends no snorm format, has neither tier in either.
pub fn tier1Supported(formats: *const Formats, extended_formats: bool) bool {
    if (!extended_formats or !rg11b10RenderableSupported(formats)) return false;
    for (&table) |*s| {
        var need: Caps = .empty;
        if (s.storage == .tier1) need.insert(.storage_write);
        if (s.render_feature == Feature.texture_formats_tier1) need.setUnion(.initMany(&.{ .color_attachment, .blend }));
        if (s.feature == c.WGPUFeatureName_TextureFormatsTier1) need.setUnion(.initMany(&.{ .color_attachment, .blend, .sampled, .filter_linear }));
        if (need.count() != 0 and !allHave(&.{s.format}, formats, need)) return false;
    }
    return true;
}

/// Whether every tier1 storage format can be read as well as written by a storage binding (`storage_read_write`): what a backend
/// whose read-only storage textures are loads of a typed view (D3D12's UAVs) needs before its shaders can use the tier's formats.
pub fn tier1StorageLoadable(formats: *const Formats) bool {
    for (&table) |*s| if (s.storage == .tier1 and !allHave(&.{s.format}, formats, .initOne(.storage_read_write))) return false;
    return true;
}

/// Whether the device offers `texture-formats-tier2` once it has tier1: every format of `tier2_read_write` a read-write storage
/// texture.
pub fn tier2Supported(formats: *const Formats) bool {
    return allHave(&tier2_read_write, formats, .initOne(.storage_read_write));
}

/// The three 32-bit float color formats the `float32-filterable` and `float32-blendable` features are about.
const float32_formats = [_]c.WGPUTextureFormat{ c.WGPUTextureFormat_R32Float, c.WGPUTextureFormat_RG32Float, c.WGPUTextureFormat_RGBA32Float };

/// Whether the device offers every format of `list` with all of `need`.
fn allHave(list: []const c.WGPUTextureFormat, formats: *const Formats, need: Caps) bool {
    for (list) |f| {
        const r = resolve(f, formats) orelse return false;
        if (!r.caps.supersetOf(need)) return false;
    }
    return true;
}

/// Whether the device offers `float32-filterable`: `r32float`, `rg32float` and `rgba32float` are sampled with linear filtering.
pub fn float32FilterableSupported(formats: *const Formats) bool {
    return allHave(&float32_formats, formats, .initMany(&.{ .sampled, .filter_linear }));
}

/// Whether the device offers `float32-blendable`: the same three formats are color attachments that blend.
pub fn float32BlendableSupported(formats: *const Formats) bool {
    return allHave(&float32_formats, formats, .initMany(&.{ .color_attachment, .blend }));
}

/// Whether the device offers `bgra8unorm-storage`: `bgra8unorm` is a storage texture.
pub fn bgra8StorageSupported(formats: *const Formats) bool {
    return allHave(&.{c.WGPUTextureFormat_BGRA8Unorm}, formats, .initOne(.storage_write));
}

/// What a texture usage needs from the device for `r`, as the first missing capability's name, or null when all is there.
/// `usage` is a `WGPUTextureUsage` mask.
pub fn missingForUsage(r: Resolved, usage: u64) ?[]const u8 {
    if (usage & c.WGPUTextureUsage_TextureBinding != 0 and !r.caps.contains(.sampled)) return "sampling";
    if (usage & c.WGPUTextureUsage_StorageBinding != 0 and !r.caps.contains(.storage_write)) return "storage binding";
    if (usage & c.WGPUTextureUsage_RenderAttachment != 0) {
        const need: Cap = if (r.spec.isDepthStencil()) .depth_stencil_attachment else .color_attachment;
        if (!r.caps.contains(need)) return "use as a render attachment";
    }
    return null;
}

/// Whether a texture of `r` with `usage` can have four samples: as a render attachment and as a sampled texture, for each of those
/// it is.
pub fn fourSamples(r: Resolved, usage: u64) bool {
    if (usage & c.WGPUTextureUsage_RenderAttachment != 0 and !r.caps.contains(.four_samples)) return false;
    if (usage & c.WGPUTextureUsage_TextureBinding != 0 and !r.caps.contains(.four_samples_sampled)) return false;
    return true;
}

/// Whether the spec lets a multisampled attachment of the format resolve (average) into a single-sampled one: the float and
/// normalised color formats, which are the blendable ones. Integer formats and `r32float` do not.
pub fn resolvable(s: *const Spec) bool {
    return s.render and s.multisample and s.blend == .yes;
}

/// Whether blending the format works on this device (the feature `float32-blendable` is the caller's to check for `.float32`).
pub fn deviceBlends(r: Resolved) bool {
    return r.caps.contains(.blend);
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

test "unknown formats, and formats the device does not offer, resolve to nothing" {
    try t.expect(spec(c.WGPUTextureFormat_Undefined) == null);
    try t.expect(spec(c.WGPUTextureFormat_BC1RGBAUnorm) == null);
    try t.expect(resolve(c.WGPUTextureFormat_BC7RGBAUnorm, &Formats.all) == null);
    var formats: Formats = .all;
    formats.set(c.WGPUTextureFormat_BC7RGBAUnorm, null); // not in the table: nothing to set
    try t.expect(resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats) != null);
    formats.set(c.WGPUTextureFormat_RGBA8Unorm, null);
    try t.expect(resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats) == null);
    formats.without(c.WGPUTextureFormat_RGBA8Unorm, .initOne(.sampled)); // nothing to take from
    try t.expect(resolve(c.WGPUTextureFormat_RGBA8Unorm, &Formats.none) == null);
    formats.set(c.WGPUTextureFormat_RGBA8Unorm, .{ .native = 37, .caps = .initOne(.sampled) });
    const r = resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats).?;
    try t.expectEqual(@as(u32, 37), r.native);
    try t.expect(r.caps.eql(.initOne(.sampled)));
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA8Unorm), r.spec.format);
}

test "every format has every capability in the default table, resolve only where the spec lets it" {
    for (table) |s| {
        const r = resolve(s.format, &Formats.all).?;
        try t.expectEqual(resolvable(&s), r.caps.contains(.resolve));
        var rest = r.caps;
        rest.remove(.resolve);
        try t.expect(rest.eql(Caps.full.differenceWith(.initOne(.resolve))));
    }
}

test "the tiers need every format they name to have the capability, and tier1 needs extended storage formats" {
    var formats: Formats = .all;
    try t.expect(rg11b10RenderableSupported(&formats));
    try t.expect(tier1Supported(&formats, true));
    try t.expect(tier2Supported(&formats));
    try t.expect(!tier1Supported(&formats, false));
    // one storage format short
    formats.without(c.WGPUTextureFormat_RG8Sint, .initOne(.storage_write));
    try t.expect(!tier1Supported(&formats, true));
    formats = .all;
    // a format the tier makes renderable that does not blend
    formats.without(c.WGPUTextureFormat_R16Unorm, .initOne(.blend));
    try t.expect(!tier1Supported(&formats, true));
    formats = .all;
    // rg11b10ufloat that does not render, which the tier implies
    formats.without(c.WGPUTextureFormat_RG11B10Ufloat, .initOne(.color_attachment));
    try t.expect(!rg11b10RenderableSupported(&formats));
    try t.expect(!tier1Supported(&formats, true));
    formats = .all;
    // tier2 asks read-write storage, which is not write-only storage
    formats.without(c.WGPUTextureFormat_RGBA32Uint, .initOne(.storage_read_write));
    try t.expect(!tier2Supported(&formats));
    try t.expect(tier1Supported(&formats, true));
}

test "the c4 features and depth32float-stencil8 need every format they name to have the capability" {
    var formats: Formats = .all;
    try t.expect(float32FilterableSupported(&formats) and float32BlendableSupported(&formats));
    try t.expect(bgra8StorageSupported(&formats) and depth32Stencil8Supported(&formats));
    // one format short of linear filtering, or of blending, is no feature (lavapipe and the Arc measure both ways)
    formats.without(c.WGPUTextureFormat_RG32Float, .initOne(.filter_linear));
    try t.expect(!float32FilterableSupported(&formats) and float32BlendableSupported(&formats));
    formats = .all;
    formats.without(c.WGPUTextureFormat_R32Float, .initOne(.blend));
    try t.expect(float32FilterableSupported(&formats) and !float32BlendableSupported(&formats));
    formats.set(c.WGPUTextureFormat_RGBA32Float, null);
    try t.expect(!float32FilterableSupported(&formats));
    formats.without(c.WGPUTextureFormat_BGRA8Unorm, .initOne(.storage_write));
    try t.expect(!bgra8StorageSupported(&formats));
    formats.without(c.WGPUTextureFormat_Depth32FloatStencil8, .initOne(.sampled));
    try t.expect(!depth32Stencil8Supported(&formats));
    formats.set(c.WGPUTextureFormat_Depth32FloatStencil8, null);
    try t.expect(!depth32Stencil8Supported(&formats));
}

test "usage checks name the missing capability" {
    var formats: Formats = .all;
    formats.without(c.WGPUTextureFormat_RGBA32Float, .initMany(&.{ .sampled, .storage_write, .blend }));
    const r = resolve(c.WGPUTextureFormat_RGBA32Float, &formats).?;
    try t.expectEqualStrings("sampling", missingForUsage(r, c.WGPUTextureUsage_TextureBinding).?);
    try t.expectEqualStrings("storage binding", missingForUsage(r, c.WGPUTextureUsage_StorageBinding).?);
    try t.expect(missingForUsage(r, c.WGPUTextureUsage_RenderAttachment | c.WGPUTextureUsage_CopySrc) == null);
    try t.expect(!deviceBlends(r));
    formats.without(c.WGPUTextureFormat_Depth32Float, .initOne(.color_attachment));
    try t.expect(missingForUsage(resolve(c.WGPUTextureFormat_Depth32Float, &formats).?, c.WGPUTextureUsage_RenderAttachment) == null);
    formats.without(c.WGPUTextureFormat_Depth16Unorm, .initOne(.depth_stencil_attachment));
    try t.expectEqualStrings("use as a render attachment", missingForUsage(resolve(c.WGPUTextureFormat_Depth16Unorm, &formats).?, c.WGPUTextureUsage_RenderAttachment).?);
    formats.without(c.WGPUTextureFormat_RGBA8Unorm, .initOne(.color_attachment));
    const rgba = resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats).?;
    try t.expectEqualStrings("use as a render attachment", missingForUsage(rgba, c.WGPUTextureUsage_RenderAttachment).?);
    try t.expect(deviceBlends(rgba));
}

test "four samples need the capability of each usage the texture has" {
    const attach = c.WGPUTextureUsage_RenderAttachment;
    const sampled = c.WGPUTextureUsage_TextureBinding;
    var formats: Formats = .all;
    try t.expect(fourSamples(resolve(c.WGPUTextureFormat_RGBA8Uint, &formats).?, attach | sampled));
    formats.without(c.WGPUTextureFormat_RGBA8Uint, .initOne(.four_samples));
    formats.without(c.WGPUTextureFormat_RGBA8Unorm, .initOne(.four_samples_sampled));
    const uint = resolve(c.WGPUTextureFormat_RGBA8Uint, &formats).?;
    const unorm = resolve(c.WGPUTextureFormat_RGBA8Unorm, &formats).?;
    try t.expect(!fourSamples(uint, attach) and fourSamples(uint, sampled) and fourSamples(uint, c.WGPUTextureUsage_CopySrc));
    try t.expect(fourSamples(unorm, attach) and !fourSamples(unorm, attach | sampled));
}
