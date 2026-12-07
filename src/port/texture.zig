//! Textures and views: creation with zero-init, `Destroy`, the getters, view resolution, and the pure rules for texture copies (the
//! layout of buffer data, copy ranges, which aspects can be copied).
//!
//! A texture is tracked whole (`state.TextureState`: one layout, the last write, the reads since). Its image comes from the device's
//! sub-allocator in device-local memory and is zero-initialised at creation by a clear in the pending writes. `Destroy` marks it
//! destroyed at once and hands the image to the device's deferred frees, which wait for its last use. A view holds its texture, so
//! an image view never outlives the image object the user can still reach; command buffers hold the views they use.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const alloc = @import("alloc.zig");
const format = @import("format.zig");
const state_mod = @import("state.zig");
const adapter_mod = @import("adapter.zig");
const device_mod = @import("device.zig");
const surface_mod = @import("surface.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;

/// The undefined values of `webgpu.h`.
pub const undefined_u32: u32 = std.math.maxInt(u32);

/// A Vulkan image and the memory it is bound to.
pub const ImageMemory = struct {
    image: vc.VkImage,
    allocation: alloc.Allocation,
};

// ---------------------------------------------------------------- descriptor rules

const usage_copy_src: u64 = c.WGPUTextureUsage_CopySrc;
const usage_copy_dst: u64 = c.WGPUTextureUsage_CopyDst;
const usage_binding: u64 = c.WGPUTextureUsage_TextureBinding;
const usage_storage: u64 = c.WGPUTextureUsage_StorageBinding;
const usage_attachment: u64 = c.WGPUTextureUsage_RenderAttachment;
const known_usage: u64 = usage_copy_src | usage_copy_dst | usage_binding | usage_storage | usage_attachment;

/// What a texture is: the descriptor with `Undefined` resolved.
pub const Info = struct {
    dimension: c.WGPUTextureDimension,
    width: u32,
    height: u32,
    depth_or_layers: u32,
    mip_levels: u32,
    sample_count: u32,
    format: c.WGPUTextureFormat,
    usage: u64,

    /// The info a descriptor asks for (an undefined dimension is 2D, as in `webgpu.h`).
    pub fn of(d: *const c.WGPUTextureDescriptor) Info {
        return .{
            .dimension = if (d.dimension == c.WGPUTextureDimension_Undefined) c.WGPUTextureDimension_2D else d.dimension,
            .width = d.size.width,
            .height = d.size.height,
            .depth_or_layers = d.size.depthOrArrayLayers,
            .mip_levels = d.mipLevelCount,
            .sample_count = d.sampleCount,
            .format = d.format,
            .usage = d.usage,
        };
    }

    /// Array layers (1 unless 2D).
    pub fn layers(self: Info) u32 {
        return if (self.dimension == c.WGPUTextureDimension_2D) self.depth_or_layers else 1;
    }

    /// Depth (1 unless 3D).
    pub fn depth(self: Info) u32 {
        return if (self.dimension == c.WGPUTextureDimension_3D) self.depth_or_layers else 1;
    }

    /// The width of mip `mip`.
    pub fn mipWidth(self: Info, mip: u32) u32 {
        return mipDim(self.width, mip);
    }

    /// The height of mip `mip`.
    pub fn mipHeight(self: Info, mip: u32) u32 {
        return mipDim(self.height, mip);
    }

    /// The depth (3D) of mip `mip`.
    pub fn mipDepth(self: Info, mip: u32) u32 {
        return mipDim(self.depth(), mip);
    }
};

/// A dimension of mip `mip`.
pub fn mipDim(v: u32, mip: u32) u32 {
    return @max(1, v >> @intCast(@min(mip, 31)));
}

/// The most mip levels a texture of this size can have.
pub fn maxMips(width: u32, height: u32, depth: u32) u32 {
    return std.math.log2_int(u32, @max(@max(width, height), depth)) + 1;
}

/// What the device offers that a descriptor is checked against.
pub const Capabilities = struct {
    limits: *const adapter_mod.Limits,
    features: adapter_mod.FeatureSet,
    props: *const format.Props,
    /// The sample counts the device supports per kind of image.
    samples: format.SampleCounts = .{},
};

/// Why `info` makes no texture on a device with `caps`, or null. The structural problems (nothing sensible to create) are always
/// reported; the WebGPU rules only in validating builds. The message is formatted into `buf`.
pub fn descriptorProblem(buf: []u8, info: Info, view_format_count: usize, caps: Capabilities) ?[]const u8 {
    if (info.dimension != c.WGPUTextureDimension_1D and info.dimension != c.WGPUTextureDimension_2D and info.dimension != c.WGPUTextureDimension_3D) return "the dimension is not 1D, 2D or 3D";
    if (info.width == 0 or info.height == 0 or info.depth_or_layers == 0) return std.fmt.bufPrint(buf, "the size {d}x{d}x{d} has a zero dimension", .{ info.width, info.height, info.depth_or_layers }) catch "the size has a zero dimension";
    const resolved = format.resolve(info.format, caps.props) orelse return std.fmt.bufPrint(buf, "the format {d} is not supported by this device", .{info.format}) catch "the format is not supported";
    if (info.mip_levels == 0 or info.mip_levels > maxMips(info.width, info.height, info.depth())) return std.fmt.bufPrint(buf, "the mip level count {d} is not between 1 and {d}", .{ info.mip_levels, maxMips(info.width, info.height, info.depth()) }) catch "the mip level count is out of range";
    if (info.sample_count != 1 and info.sample_count != 4) return std.fmt.bufPrint(buf, "the sample count {d} is not 1 or 4", .{info.sample_count}) catch "the sample count is not 1 or 4";
    if (info.sample_count != 1) {
        // What Vulkan takes of a multisampled image: one 2D level and layer, and no storage binding.
        if (info.dimension != c.WGPUTextureDimension_2D or info.depth_or_layers != 1 or info.mip_levels != 1) return "a multisampled texture is 2D with one mip level and one layer";
        if (info.usage & usage_storage != 0) return "a multisampled texture cannot be a storage binding";
    }
    if (view_format_count != 0) return "view formats are not supported by the port";
    if (!errors.validation) return null;

    const spec = resolved.spec;
    if (spec.feature) |f| {
        if (adapter_mod.featureFromName(f)) |feature| {
            if (!caps.features.contains(feature)) return std.fmt.bufPrint(buf, "the format {s} needs a feature the device was not created with", .{spec.name}) catch "the format needs a feature";
        }
    }
    if (info.usage == 0) return "the usage is empty";
    if (info.usage & ~known_usage != 0) return std.fmt.bufPrint(buf, "the usage 0x{x} has bits that name no texture usage", .{info.usage}) catch "the usage has unknown bits";
    const l = caps.limits;
    switch (info.dimension) {
        c.WGPUTextureDimension_1D => {
            if (info.height != 1 or info.depth_or_layers != 1) return "a 1D texture has height and depth 1";
            if (info.width > l.maxTextureDimension1D) return std.fmt.bufPrint(buf, "the width {d} is above maxTextureDimension1D {d}", .{ info.width, l.maxTextureDimension1D }) catch "the width is too large";
            if (info.mip_levels != 1) return "a 1D texture has one mip level";
            if (spec.isDepthStencil()) return "a 1D texture cannot have a depth or stencil format";
            if (info.usage & usage_attachment != 0) return "a 1D texture cannot be a render attachment";
        },
        c.WGPUTextureDimension_2D => {
            if (info.width > l.maxTextureDimension2D or info.height > l.maxTextureDimension2D) return std.fmt.bufPrint(buf, "the size {d}x{d} is above maxTextureDimension2D {d}", .{ info.width, info.height, l.maxTextureDimension2D }) catch "the size is too large";
            if (info.depth_or_layers > l.maxTextureArrayLayers) return std.fmt.bufPrint(buf, "the layer count {d} is above maxTextureArrayLayers {d}", .{ info.depth_or_layers, l.maxTextureArrayLayers }) catch "too many layers";
        },
        else => {
            if (info.width > l.maxTextureDimension3D or info.height > l.maxTextureDimension3D or info.depth_or_layers > l.maxTextureDimension3D) return std.fmt.bufPrint(buf, "the size {d}x{d}x{d} is above maxTextureDimension3D {d}", .{ info.width, info.height, info.depth_or_layers, l.maxTextureDimension3D }) catch "the size is too large";
            if (spec.isDepthStencil()) return "a 3D texture cannot have a depth or stencil format";
        },
    }
    if (info.sample_count != 1) {
        if (!spec.multisample) return std.fmt.bufPrint(buf, "the format {s} cannot be multisampled", .{spec.name}) catch "the format cannot be multisampled";
        if (info.usage & usage_attachment == 0) return "a multisampled texture is a render attachment";
        if (!format.fourSamples(resolved, info.usage, caps.samples)) return std.fmt.bufPrint(buf, "this device cannot multisample {s} with this usage", .{spec.name}) catch "the device cannot multisample the format";
    }
    if (info.usage & usage_attachment != 0 and !spec.render) return std.fmt.bufPrint(buf, "the format {s} cannot be a render attachment", .{spec.name}) catch "the format cannot be a render attachment";
    if (info.usage & usage_storage != 0) {
        if (!format.storageAllowed(spec, caps.features.contains(.bgra8_unorm_storage))) return std.fmt.bufPrint(buf, "the format {s} cannot be a storage binding on this device", .{spec.name}) catch "the format cannot be a storage binding";
    }
    if (format.missingForUsage(resolved, info.usage)) |what| return std.fmt.bufPrint(buf, "this device cannot use {s} for {s}", .{ spec.name, what }) catch "the device cannot use the format that way";
    return null;
}

// ---------------------------------------------------------------- views

/// A view descriptor with every `Undefined` resolved.
pub const ViewInfo = struct {
    format: c.WGPUTextureFormat,
    dimension: c.WGPUTextureViewDimension,
    base_mip: u32,
    mip_count: u32,
    base_layer: u32,
    layer_count: u32,
    aspect: format.Aspect,
    usage: u64,
};

/// The resolved view for `d` on a texture of `tex`, or why it is invalid (formatted into `buf`).
pub fn resolveView(buf: []u8, tex: Info, d: *const c.WGPUTextureViewDescriptor) union(enum) { ok: ViewInfo, problem: []const u8 } {
    const spec = format.spec(tex.format) orelse return .{ .problem = "the texture's format is unknown" };
    const fmt = if (d.format == c.WGPUTextureFormat_Undefined) tex.format else d.format;
    const aspect = format.aspectOf(spec, d.aspect) orelse return .{ .problem = "the format has no such aspect" };
    if (fmt != tex.format) {
        // The one other format a view may have: the own format of the single aspect it shows (stencil8 for the stencil of a
        // depth-stencil texture).
        const single = d.aspect == c.WGPUTextureAspect_DepthOnly or d.aspect == c.WGPUTextureAspect_StencilOnly;
        const own = if (single) format.aspectFormat(spec, aspect) else null;
        if (own != fmt) return .{ .problem = "the view's format differs from the texture's, and the port has no view formats" };
    }
    const dimension: c.WGPUTextureViewDimension = if (d.dimension != c.WGPUTextureViewDimension_Undefined) d.dimension else switch (tex.dimension) {
        c.WGPUTextureDimension_1D => c.WGPUTextureViewDimension_1D,
        c.WGPUTextureDimension_3D => c.WGPUTextureViewDimension_3D,
        else => if (tex.depth_or_layers == 1) c.WGPUTextureViewDimension_2D else c.WGPUTextureViewDimension_2DArray,
    };
    const mip_count = if (d.mipLevelCount == undefined_u32) (if (d.baseMipLevel < tex.mip_levels) tex.mip_levels - d.baseMipLevel else 0) else d.mipLevelCount;
    const layer_count = if (d.arrayLayerCount != undefined_u32) d.arrayLayerCount else switch (dimension) {
        c.WGPUTextureViewDimension_1D, c.WGPUTextureViewDimension_2D, c.WGPUTextureViewDimension_3D => 1,
        c.WGPUTextureViewDimension_Cube => 6,
        else => if (d.baseArrayLayer < tex.depth_or_layers) tex.depth_or_layers - d.baseArrayLayer else 0,
    };
    const resolved: ViewInfo = .{
        .format = fmt,
        .dimension = dimension,
        .base_mip = d.baseMipLevel,
        .mip_count = mip_count,
        .base_layer = d.baseArrayLayer,
        .layer_count = layer_count,
        .aspect = aspect,
        .usage = if (d.usage == 0) tex.usage else d.usage,
    };
    // The ranges are what the Vulkan view is made from, so they are always checked.
    if (mip_count == 0 or d.baseMipLevel >= tex.mip_levels or mip_count > tex.mip_levels - d.baseMipLevel) {
        return .{ .problem = std.fmt.bufPrint(buf, "the mip range {d}+{d} is not inside the texture's {d} levels", .{ d.baseMipLevel, mip_count, tex.mip_levels }) catch "the mip range is out of range" };
    }
    const total_layers = if (tex.dimension == c.WGPUTextureDimension_3D) 1 else tex.depth_or_layers;
    if (layer_count == 0 or d.baseArrayLayer >= total_layers or layer_count > total_layers - d.baseArrayLayer) {
        return .{ .problem = std.fmt.bufPrint(buf, "the layer range {d}+{d} is not inside the texture's {d} layers", .{ d.baseArrayLayer, layer_count, total_layers }) catch "the layer range is out of range" };
    }
    if (!errors.validation) return .{ .ok = resolved };
    const texture_dimension_ok = switch (dimension) {
        c.WGPUTextureViewDimension_1D => tex.dimension == c.WGPUTextureDimension_1D,
        c.WGPUTextureViewDimension_3D => tex.dimension == c.WGPUTextureDimension_3D,
        c.WGPUTextureViewDimension_2D, c.WGPUTextureViewDimension_2DArray, c.WGPUTextureViewDimension_Cube, c.WGPUTextureViewDimension_CubeArray => tex.dimension == c.WGPUTextureDimension_2D,
        else => false,
    };
    if (!texture_dimension_ok) return .{ .problem = "the view's dimension does not fit the texture's" };
    switch (dimension) {
        c.WGPUTextureViewDimension_1D, c.WGPUTextureViewDimension_2D, c.WGPUTextureViewDimension_3D => if (layer_count != 1) return .{ .problem = "a 1D, 2D or 3D view has one array layer" },
        c.WGPUTextureViewDimension_Cube => if (layer_count != 6 or tex.width != tex.height) return .{ .problem = "a cube view has six layers of a square texture" },
        c.WGPUTextureViewDimension_CubeArray => if (layer_count % 6 != 0 or tex.width != tex.height) return .{ .problem = "a cube array view has a multiple of six layers of a square texture" },
        else => {},
    }
    if (tex.sample_count != 1 and dimension != c.WGPUTextureViewDimension_2D) return .{ .problem = "a multisampled texture only has 2D views" };
    if (resolved.usage & ~tex.usage != 0) return .{ .problem = "the view's usage is not a subset of the texture's" };
    return .{ .ok = resolved };
}

/// The Vulkan view type of a resolved dimension.
pub fn vkViewType(dimension: c.WGPUTextureViewDimension) vc.VkImageViewType {
    return switch (dimension) {
        c.WGPUTextureViewDimension_1D => vc.VK_IMAGE_VIEW_TYPE_1D,
        c.WGPUTextureViewDimension_2DArray => vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY,
        c.WGPUTextureViewDimension_Cube => vc.VK_IMAGE_VIEW_TYPE_CUBE,
        c.WGPUTextureViewDimension_CubeArray => vc.VK_IMAGE_VIEW_TYPE_CUBE_ARRAY,
        c.WGPUTextureViewDimension_3D => vc.VK_IMAGE_VIEW_TYPE_3D,
        else => vc.VK_IMAGE_VIEW_TYPE_2D,
    };
}

/// The layout sampled bindings of a texture of `usage` use (`state.TextureState.sampled_layout`): `GENERAL` when the texture can be
/// an attachment or a storage binding as well, so that a scope mixing those uses and its descriptors agree on one layout.
pub fn sampledLayout(usage: u64) vc.VkImageLayout {
    return if (usage & (usage_attachment | usage_storage) != 0) vc.VK_IMAGE_LAYOUT_GENERAL else vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL;
}

/// The Vulkan image usage for a WebGPU usage on `r`. Every image can be a transfer destination, for zero-init.
pub fn vkUsage(usage: u64, r: format.Resolved) vc.VkImageUsageFlags {
    var f: vc.VkImageUsageFlags = vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT;
    if (usage & usage_copy_src != 0) f |= vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT;
    if (usage & usage_binding != 0) f |= vc.VK_IMAGE_USAGE_SAMPLED_BIT;
    if (usage & usage_storage != 0) f |= vc.VK_IMAGE_USAGE_STORAGE_BIT;
    if (usage & usage_attachment != 0) f |= if (r.spec.isDepthStencil()) vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT else vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT;
    return f;
}

/// The `VkImageCreateInfo` for a texture of `info` made of `r`.
pub fn imageInfo(info: Info, r: format.Resolved) vc.VkImageCreateInfo {
    const is_3d = info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .sType = vc.VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .flags = if (info.dimension == c.WGPUTextureDimension_2D and info.depth_or_layers >= 6 and info.width == info.height) vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT else 0, // a multisampled texture has one layer
        .imageType = switch (info.dimension) {
            c.WGPUTextureDimension_1D => vc.VK_IMAGE_TYPE_1D,
            c.WGPUTextureDimension_3D => vc.VK_IMAGE_TYPE_3D,
            else => vc.VK_IMAGE_TYPE_2D,
        },
        .format = r.vk_format,
        .extent = .{ .width = info.width, .height = info.height, .depth = if (is_3d) info.depth_or_layers else 1 },
        .mipLevels = info.mip_levels,
        .arrayLayers = info.layers(),
        .samples = if (info.sample_count == 4) vc.VK_SAMPLE_COUNT_4_BIT else vc.VK_SAMPLE_COUNT_1_BIT,
        .tiling = vc.VK_IMAGE_TILING_OPTIMAL,
        .usage = vkUsage(info.usage, r),
        .sharingMode = vc.VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED,
    };
}

// ---------------------------------------------------------------- copy rules

/// A `WGPUOrigin3D`/`WGPUExtent3D` triple.
pub const Triple = struct {
    x: u32 = 0,
    y: u32 = 0,
    z: u32 = 0,
};

/// One side of a copy that names texels.
pub const TexelRegion = struct {
    mip: u32,
    origin: Triple,
    aspect: format.Aspect,
};

/// The layout of buffer data a copy reads or writes, with the undefined strides still undefined.
pub const DataLayout = struct {
    offset: u64,
    bytes_per_row: u32,
    rows_per_image: u32,
};

/// Why the data layout `layout` does not fit a copy of `extent` of `texel`-byte texels into `available` bytes, or null ("validating
/// linear texture data"). `row_alignment` is 256 for encoder copies and 1 for `writeTexture`. These bounds are always checked: they
/// decide which bytes of the buffer (or the caller's data) the copy touches.
pub fn layoutProblem(buf: []u8, layout: DataLayout, texel: u32, extent: Triple, available: u64, row_alignment: u32) ?[]const u8 {
    const row_given = layout.bytes_per_row != undefined_u32;
    const rows_given = layout.rows_per_image != undefined_u32;
    const bytes_in_last_row = @as(u64, extent.x) * texel;
    if (extent.y > 1 and !row_given) return "bytesPerRow is needed to copy more than one row";
    if (extent.z > 1 and (!row_given or !rows_given)) return "bytesPerRow and rowsPerImage are needed to copy more than one image";
    if (row_given and bytes_in_last_row > layout.bytes_per_row) return std.fmt.bufPrint(buf, "bytesPerRow {d} is smaller than a row of the copy ({d} bytes)", .{ layout.bytes_per_row, bytes_in_last_row }) catch "bytesPerRow is smaller than a row";
    if (rows_given and extent.y > layout.rows_per_image) return std.fmt.bufPrint(buf, "rowsPerImage {d} is smaller than the copy's {d} rows", .{ layout.rows_per_image, extent.y }) catch "rowsPerImage is smaller than the copy";
    if (errors.validation and row_given and layout.bytes_per_row % row_alignment != 0) return std.fmt.bufPrint(buf, "bytesPerRow {d} is not a multiple of {d}", .{ layout.bytes_per_row, row_alignment }) catch "bytesPerRow is not aligned";
    const needed = requiredBytes(layout, texel, extent);
    if (layout.offset > available or needed > available - layout.offset) return std.fmt.bufPrint(buf, "the copy needs {d} bytes at offset {d} but there are {d}", .{ needed, layout.offset, available }) catch "the copy does not fit the data";
    return null;
}

/// The bytes a copy of `extent` reads or writes from `layout.offset` on, by the spec's formula: `bytesPerRow * rowsPerImage *
/// (depth - 1)` when there is depth, plus `bytesPerRow * (height - 1) + bytesInLastRow` when there is height (each term stands
/// alone: an empty width still needs the rows' strides). Saturates instead of overflowing.
pub fn requiredBytes(layout: DataLayout, texel: u32, extent: Triple) u64 {
    const row: u64 = if (layout.bytes_per_row == undefined_u32) @as(u64, extent.x) * texel else layout.bytes_per_row;
    const rows: u64 = if (layout.rows_per_image == undefined_u32) extent.y else layout.rows_per_image;
    const images: u64 = if (extent.z > 0) row *| rows *| (extent.z - 1) else 0;
    const last: u64 = if (extent.y > 0) (row *| (extent.y - 1)) +| (@as(u64, extent.x) * texel) else 0;
    return images +| last;
}

/// Why a copy of `extent` at `region` does not fit mip `region.mip` of a texture of `info`, or null. Always checked: the numbers
/// become Vulkan offsets and extents.
pub fn rangeProblem(buf: []u8, info: Info, region: TexelRegion, extent: Triple) ?[]const u8 {
    if (region.mip >= info.mip_levels) return std.fmt.bufPrint(buf, "mip level {d} is not one of the texture's {d}", .{ region.mip, info.mip_levels }) catch "the mip level is out of range";
    const w = info.mipWidth(region.mip);
    const h = info.mipHeight(region.mip);
    const d: u32 = if (info.dimension == c.WGPUTextureDimension_3D) info.mipDepth(region.mip) else info.layers();
    const o = region.origin;
    if (@as(u64, o.x) + extent.x > w or @as(u64, o.y) + extent.y > h or @as(u64, o.z) + extent.z > d) {
        return std.fmt.bufPrint(buf, "the copy of {d}x{d}x{d} at ({d},{d},{d}) is outside the mip level's {d}x{d}x{d}", .{ extent.x, extent.y, extent.z, o.x, o.y, o.z, w, h, d }) catch "the copy is outside the texture";
    }
    return null;
}

/// Whether two regions of one texture overlap, so a copy between them is invalid: the same mip and layer ranges that meet. The
/// subresource of a 3D texture is the whole mip level, so two regions of one mip always overlap.
pub fn overlaps(three_d: bool, a: TexelRegion, a_extent: Triple, b: TexelRegion, b_extent: Triple) bool {
    if (a.mip != b.mip) return false;
    if (three_d) return true;
    return a.origin.z < b.origin.z + b_extent.z and b.origin.z < a.origin.z + a_extent.z;
}

/// The Vulkan region of a copy between a buffer and a texture. `row_texels` and `image_rows` are the buffer's `bytesPerRow`
/// expressed in texels and its `rowsPerImage` (zero meaning tightly packed).
pub fn bufferImageRegion(info: Info, r: format.Resolved, region: TexelRegion, extent: Triple, offset: u64, row_texels: u32, image_rows: u32) vc.VkBufferImageCopy {
    const is_3d = info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .bufferOffset = offset,
        .bufferRowLength = row_texels,
        .bufferImageHeight = image_rows,
        .imageSubresource = .{ .aspectMask = format.vkAspectMask(r, region.aspect), .mipLevel = region.mip, .baseArrayLayer = if (is_3d) 0 else region.origin.z, .layerCount = if (is_3d) 1 else extent.z },
        .imageOffset = .{ .x = @intCast(region.origin.x), .y = @intCast(region.origin.y), .z = if (is_3d) @intCast(region.origin.z) else 0 },
        .imageExtent = .{ .width = extent.x, .height = extent.y, .depth = if (is_3d) extent.z else 1 },
    };
}

/// The subresources a copy of `extent` at `region` touches, in the form `Texture` tracks initialisation in: the layers it spans
/// for a 2D texture, the one subresource of the mip for the others.
pub fn copyRange(info: Info, region: TexelRegion, extent: Triple) Texture.SubRange {
    const is_2d = info.dimension == c.WGPUTextureDimension_2D;
    return .{ .mip = region.mip, .layer = if (is_2d) region.origin.z else 0, .layers = if (is_2d) extent.z else 1, .aspect = region.aspect };
}

/// Whether a copy of `extent` at `region` overwrites every texel of each subresource it touches (all of a mip's width and height,
/// and for a 3D texture all of its depth), so it initialises them without a clear.
pub fn coversWhole(info: Info, region: TexelRegion, extent: Triple) bool {
    const whole_depth = info.dimension != c.WGPUTextureDimension_3D or (region.origin.z == 0 and extent.z == info.mipDepth(region.mip));
    return region.origin.x == 0 and region.origin.y == 0 and extent.x == info.mipWidth(region.mip) and extent.y == info.mipHeight(region.mip) and whole_depth;
}

// ---------------------------------------------------------------- the objects

/// A texture.
pub const Texture = struct {
    object: object.Object,
    device: *Device,
    /// Never reused, unlike the address.
    id: u64,
    info: Info,
    /// The format as this device has it; null on an invalid texture whose format was never resolved.
    resolved: ?format.Resolved = null,

    // Guarded by `device.mutex`.
    image: vc.VkImage = null,
    allocation: ?alloc.Allocation = null,
    tracker: state_mod.TextureState = .{},
    /// The serial of the last submission (or pending write) that uses the texture.
    last_use_serial: u64 = 0,
    /// One bit per subresource (mip, layer, aspect), set once its contents are defined. A texture starts with none set and is
    /// never cleared at creation: the first use that reads a subresource zero-fills it (`translate.ensureInit`), a use that
    /// overwrites it whole just sets the bit, and a discarded attachment clears it again. Read and written only where the queue
    /// order is known, by `translate.record` and the pending-writes recorders, both under the device mutex.
    init_bits: []u64 = &.{},
    /// Bits per (mip, layer): 2 for a format with both depth and stencil, else 1.
    aspect_count: u8 = 1,
    /// Set on a surface texture, whose `image` belongs to a swapchain (the texture holds a reference to it).
    swap: ?Presentable = null,

    pub const kind: object.Kind = .texture;

    /// What a surface texture knows of its swapchain image.
    pub const Presentable = struct {
        chain: *surface_mod.Swapchain,
        index: u32,
        /// The acquire semaphore of the image.
        slot: *surface_mod.Slot,
        /// Whether no submission has taken the acquire semaphore yet. Guarded by the device mutex.
        wait_pending: bool,
    };

    /// A range of subresources: `mips` levels from `mip`, `layers` layers from `layer`, and `aspect`.
    pub const SubRange = struct {
        mip: u32,
        mips: u32 = 1,
        layer: u32,
        layers: u32,
        aspect: format.Aspect,
    };

    /// A run of `layers` consecutive uninitialised layers of one mip and aspect (`aspect_index` 0 is color or depth, 1 stencil).
    pub const Run = struct { mip: u32, layer: u32, layers: u32, aspect_index: u8 };

    fn aspectIndices(self: *const Texture, aspect: format.Aspect) [2]u8 {
        if (self.aspect_count == 1) return .{ 0, 1 };
        return switch (aspect) {
            .depth => .{ 0, 1 },
            .stencil => .{ 1, 2 },
            .all => .{ 0, 2 },
        };
    }

    fn bitOf(self: *const Texture, mip: u32, layer: u32, aspect_index: u8) usize {
        return (@as(usize, mip) * self.info.layers() + layer) * self.aspect_count + aspect_index;
    }

    fn setBit(self: *Texture, i: usize, on: bool) void {
        const mask = @as(u64, 1) << @intCast(i % 64);
        if (on) self.init_bits[i / 64] |= mask else self.init_bits[i / 64] &= ~mask;
    }

    fn bitIsSet(self: *const Texture, i: usize) bool {
        return self.init_bits[i / 64] & (@as(u64, 1) << @intCast(i % 64)) != 0;
    }

    /// Marks the subresources of `r` initialised or, with `on` false, uninitialised. Caller holds the device mutex.
    pub fn setInitLocked(self: *Texture, r: SubRange, on: bool) void {
        const asp = self.aspectIndices(r.aspect);
        var m = r.mip;
        while (m < r.mip + r.mips) : (m += 1) {
            var a = asp[0];
            while (a < asp[1]) : (a += 1) {
                var l = r.layer;
                while (l < r.layer + r.layers) : (l += 1) self.setBit(self.bitOf(m, l, a), on);
            }
        }
    }

    /// Whether any subresource of `r` is uninitialised. Caller holds the device mutex.
    pub fn isUninitLocked(self: *const Texture, r: SubRange) bool {
        const asp = self.aspectIndices(r.aspect);
        var m = r.mip;
        while (m < r.mip + r.mips) : (m += 1) {
            var a = asp[0];
            while (a < asp[1]) : (a += 1) {
                var l = r.layer;
                while (l < r.layer + r.layers) : (l += 1) {
                    if (!self.bitIsSet(self.bitOf(m, l, a))) return true;
                }
            }
        }
        return false;
    }

    /// Writes the uninitialised subresources of `r` into `out` as runs of layers and marks them initialised (the caller clears
    /// them). Returns how many runs it wrote; a full `out` means there may be more. Caller holds the device mutex.
    pub fn takeUninitLocked(self: *Texture, r: SubRange, out: []Run) usize {
        const asp = self.aspectIndices(r.aspect);
        var n: usize = 0;
        var m = r.mip;
        while (m < r.mip + r.mips) : (m += 1) {
            var a = asp[0];
            while (a < asp[1]) : (a += 1) {
                var l = r.layer;
                while (l < r.layer + r.layers) {
                    if (self.bitIsSet(self.bitOf(m, l, a))) {
                        l += 1;
                        continue;
                    }
                    if (n == out.len) return n;
                    var end = l;
                    while (end < r.layer + r.layers and !self.bitIsSet(self.bitOf(m, end, a))) end += 1;
                    out[n] = .{ .mip = m, .layer = l, .layers = end - l, .aspect_index = a };
                    n += 1;
                    self.setInitLocked(.{ .mip = m, .layer = l, .layers = end - l, .aspect = if (self.aspect_count == 1) .all else if (a == 0) .depth else .stencil }, true);
                    l = end;
                }
            }
        }
        return n;
    }

    /// The Vulkan aspect mask of the aspect index of a run.
    pub fn runAspectMask(self: *const Texture, aspect_index: u8) vc.VkImageAspectFlags {
        if (self.aspect_count == 1) return self.imageAspects();
        return if (aspect_index == 0) vc.VK_IMAGE_ASPECT_DEPTH_BIT else vc.VK_IMAGE_ASPECT_STENCIL_BIT;
    }

    /// A texture for `desc`: valid, or invalid (with the descriptor's size and format) after reporting why. Only failing to allocate
    /// the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUTextureDescriptor) Allocator.Error!*Texture {
        const self = try dev.gpa().create(Texture);
        self.* = .{ .object = .init(.texture), .device = dev, .id = dev.instance().nextId(), .info = Info.of(desc) };
        object.retain(dev);
        var text: [256]u8 = undefined;
        var lost: ?events.Entry = null;
        var problem: ?struct { kind: errors.Kind, message: []const u8 } = null;
        const caps: Capabilities = .{ .limits = &dev.limits, .features = dev.features, .props = &dev.adapter.desc.format_props, .samples = dev.adapter.desc.sample_counts };
        if (dev.isLost()) {
            self.object.setState(.invalid);
        } else if (descriptorProblem(&text, self.info, desc.viewFormatCount, caps)) |m| {
            problem = .{ .kind = .validation, .message = m };
        } else {
            self.resolved = format.resolve(self.info.format, caps.props).?;
            dev.mutex.lock();
            self.allocateLocked() catch |e| {
                if (e == error.DeviceLost) {
                    dev.loseOnError("creating a texture", e, &lost);
                } else {
                    problem = .{ .kind = .out_of_memory, .message = std.fmt.bufPrint(&text, "cannot create a {d}x{d} texture: {t}", .{ self.info.width, self.info.height, e }) catch "cannot create the texture" };
                }
            };
            dev.mutex.unlock();
        }
        if (problem != null or lost != null) self.object.setState(.invalid);
        if (lost) |e| dev.instance().deliver(e, dev.lostMode());
        if (problem) |p| dev.fail(p.kind, "wgpuDeviceCreateTexture", "{s}", .{p.message});
        return self;
    }

    /// A texture for a swapchain image of `info`, made before the image is acquired so that acquiring cannot fail for want of
    /// memory. It owns no image yet: `Surface.acquire` fills in `image` and `swap`. Its subresource starts uninitialised, like every
    /// texture's: the contents of an acquired image are undefined, so a load becomes a clear to zero.
    pub fn createPresentable(dev: *Device, info: Info, resolved: format.Resolved) Allocator.Error!*Texture {
        const self = try dev.gpa().create(Texture);
        errdefer dev.gpa().destroy(self);
        const words = try dev.gpa().alloc(u64, 1);
        words[0] = 0;
        // The tracker starts as if ALL_COMMANDS had written the image: the first transition then waits for that stage, which is the
        // stage the acquire semaphore is waited on at, so the transition cannot overlap the presentation engine's use.
        const after_acquire: state_mod.TextureState = .{ .sampled_layout = sampledLayout(info.usage), .used = true, .layout = vc.VK_IMAGE_LAYOUT_UNDEFINED, .write = .{ .stage = vc.VK_PIPELINE_STAGE_2_ALL_COMMANDS_BIT } };
        self.* = .{ .object = .init(.texture), .device = dev, .id = dev.instance().nextId(), .info = info, .resolved = resolved, .init_bits = words, .tracker = after_acquire };
        object.retain(dev);
        return self;
    }

    /// Takes the acquire semaphore of a surface texture into the next submission the first time a command uses it. Caller holds the
    /// device mutex and has checked `Device.surfaceWaitRoom`.
    pub fn useSurfaceLocked(self: *Texture) void {
        const s = &(self.swap orelse return);
        if (!s.wait_pending) return;
        s.wait_pending = false;
        self.device.noteSurfaceWaitLocked(s.slot);
    }

    /// Creates the image and binds its memory. The contents are not cleared: every subresource starts uninitialised (see
    /// `init_bits`). Caller holds the device mutex; on failure nothing is left behind.
    fn allocateLocked(self: *Texture) (vk.Error || error{OutOfMemory})!void {
        const dev = self.device;
        const r = self.resolved.?;
        const aspects: u8 = if (r.spec.aspects.depth and r.spec.aspects.stencil) 2 else 1;
        const bits = @as(usize, self.info.mip_levels) * self.info.layers() * aspects;
        const words = try dev.gpa().alloc(u64, (bits + 63) / 64);
        errdefer dev.gpa().free(words);
        @memset(words, 0);
        const mem = try dev.createImageLocked(&imageInfo(self.info, r));
        self.init_bits = words;
        self.aspect_count = aspects;
        self.image = mem.image;
        self.allocation = mem.allocation;
        self.tracker.sampled_layout = sampledLayout(self.info.usage);
    }

    /// Frees the texture once its last reference is gone: nothing uses it any more, so its image goes at the next retire.
    pub fn destroy(self: *Texture) void {
        const dev = self.device;
        dev.mutex.lock();
        self.releaseResourcesLocked();
        dev.mutex.unlock();
        const chain = if (self.swap) |s| s.chain else null;
        dev.gpa().free(self.init_bits);
        self.object.poison();
        dev.gpa().destroy(self);
        if (chain) |ch| object.release(ch);
        object.release(dev);
    }

    /// Gives the image and its memory to the device's deferred frees. Caller holds the mutex.
    fn releaseResourcesLocked(self: *Texture) void {
        if (self.allocation) |a| {
            self.device.freeImageLocked(.{ .image = self.image, .allocation = a }, self.last_use_serial);
            self.image = null;
            self.allocation = null;
        }
    }

    /// `wgpuTextureDestroy`: the texture is unusable from now on and its image is freed once the GPU is done with it.
    pub fn destroyNow(self: *Texture) void {
        if (self.object.state() == .invalid) return;
        if (self.swap != null) return self.device.fail(.validation, "wgpuTextureDestroy", "a surface texture cannot be destroyed; present it or reconfigure the surface", .{});
        const dev = self.device;
        dev.mutex.lock();
        self.object.setState(.destroyed);
        self.releaseResourcesLocked();
        dev.mutex.unlock();
    }

    /// Why a call on this texture cannot go ahead because of its state, or null.
    pub fn stateProblem(self: *const Texture) ?[]const u8 {
        return switch (self.object.state()) {
            .valid => null,
            .invalid => "the texture is invalid",
            .destroyed => "the texture was destroyed",
        };
    }

    /// The Vulkan aspects of the image (valid textures only).
    pub fn imageAspects(self: *const Texture) vc.VkImageAspectFlags {
        return self.resolved.?.imageAspects();
    }

    /// `wgpuTextureCreateView`: a view for `desc` (null means the defaults), valid or invalid after reporting why.
    pub fn createView(self: *Texture, desc: ?*const c.WGPUTextureViewDescriptor) Allocator.Error!*TextureView {
        return TextureView.create(self, desc);
    }
};

/// A view of a texture. It holds the texture.
pub const TextureView = struct {
    object: object.Object,
    texture: *Texture,
    info: ViewInfo,
    /// Set once at creation, null on an invalid view.
    handle: vc.VkImageView = null,

    pub const kind: object.Kind = .texture_view;

    /// A view of `tex`; the view holds a reference to it.
    pub fn create(tex: *Texture, desc: ?*const c.WGPUTextureViewDescriptor) Allocator.Error!*TextureView {
        const dev = tex.device;
        const self = try dev.gpa().create(TextureView);
        const defaults: c.WGPUTextureViewDescriptor = .{ .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
        const d = desc orelse &defaults;
        self.* = .{ .object = .init(.texture_view), .texture = tex, .info = undefined };
        object.retain(tex);
        var text: [256]u8 = undefined;
        var lost: ?events.Entry = null;
        var problem: ?struct { kind: errors.Kind, message: []const u8 } = null;
        if (dev.isLost()) {
            self.info = placeholder(tex);
            self.object.setState(.invalid);
        } else if (tex.object.state() == .invalid) {
            self.info = placeholder(tex);
            problem = .{ .kind = .validation, .message = "the texture is invalid" };
        } else switch (resolveView(&text, tex.info, d)) {
            .problem => |m| {
                self.info = placeholder(tex);
                problem = .{ .kind = .validation, .message = m };
            },
            .ok => |info| {
                self.info = info;
                dev.mutex.lock();
                self.makeLocked() catch |e| {
                    if (e == error.DeviceLost) {
                        dev.loseOnError("creating a texture view", e, &lost);
                    } else {
                        problem = .{ .kind = .out_of_memory, .message = std.fmt.bufPrint(&text, "cannot create the view: {t}", .{e}) catch "cannot create the view" };
                    }
                };
                dev.mutex.unlock();
            },
        }
        if (problem != null or lost != null) self.object.setState(.invalid);
        if (lost) |e| dev.instance().deliver(e, dev.lostMode());
        if (problem) |p| dev.fail(p.kind, "wgpuTextureCreateView", "{s}", .{p.message});
        return self;
    }

    fn placeholder(tex: *const Texture) ViewInfo {
        return .{ .format = tex.info.format, .dimension = c.WGPUTextureViewDimension_2D, .base_mip = 0, .mip_count = 1, .base_layer = 0, .layer_count = 1, .aspect = .all, .usage = 0 };
    }

    /// Makes the Vulkan view. Caller holds the device mutex, which is what `Destroy` takes to free the image: a texture destroyed
    /// by now (before the call or while it was starting) gets a valid view with no Vulkan view, which `submit` refuses to use.
    fn makeLocked(self: *TextureView) vk.Error!void {
        const tex = self.texture;
        if (tex.object.state() == .destroyed) return;
        const r = tex.resolved.?;
        const info: vc.VkImageViewCreateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            .image = tex.image,
            .viewType = vkViewType(self.info.dimension),
            .format = r.vk_format,
            .subresourceRange = .{
                .aspectMask = format.vkAspectMask(r, self.info.aspect),
                .baseMipLevel = self.info.base_mip,
                .levelCount = self.info.mip_count,
                .baseArrayLayer = self.info.base_layer,
                .layerCount = self.info.layer_count,
            },
        };
        self.handle = try tex.device.createViewLocked(&info);
    }

    /// Frees the view when its last reference is gone, which no submission holds any more.
    pub fn destroy(self: *TextureView) void {
        const tex = self.texture;
        const dev = tex.device;
        if (self.handle != null) dev.fns.vkDestroyImageView.?(dev.handle, self.handle, null);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(tex);
    }

    /// Why a pass or command cannot use this view because of its state or its texture's, or null.
    pub fn stateProblem(self: *const TextureView) ?[]const u8 {
        if (self.object.state() == .invalid) return "the texture view is invalid";
        return self.texture.stateProblem();
    }

    /// Width of the view's base mip.
    pub fn width(self: *const TextureView) u32 {
        return self.texture.info.mipWidth(self.info.base_mip);
    }

    /// Height of the view's base mip.
    pub fn height(self: *const TextureView) u32 {
        return self.texture.info.mipHeight(self.info.base_mip);
    }
};

// ---------------------------------------------------------------- tests

const t = std.testing;

fn info2d(w: u32, h: u32, layers: u32, mips: u32, usage: u64) Info {
    return .{ .dimension = c.WGPUTextureDimension_2D, .width = w, .height = h, .depth_or_layers = layers, .mip_levels = mips, .sample_count = 1, .format = c.WGPUTextureFormat_RGBA8Unorm, .usage = usage };
}

fn capsOf(l: *const adapter_mod.Limits, p: *const format.Props, features: adapter_mod.FeatureSet) Capabilities {
    return .{ .limits = l, .features = features, .props = p };
}

test "sampled bindings use GENERAL on textures that can be attachments or storage, the read-only layout otherwise" {
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), sampledLayout(usage_binding | usage_copy_dst | usage_copy_src));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), sampledLayout(usage_binding | usage_attachment));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), sampledLayout(usage_binding | usage_storage));
}

test "mip counts: dimensions halve down to one and the chain is as long as the largest side allows" {
    try t.expectEqual(@as(u32, 1), mipDim(1, 3));
    try t.expectEqual(@as(u32, 4), mipDim(32, 3));
    try t.expectEqual(@as(u32, 1), mipDim(5, 9));
    try t.expectEqual(@as(u32, 1), mipDim(7, 40)); // shifting by the width of the type is not UB
    try t.expectEqual(@as(u32, 1), maxMips(1, 1, 1));
    try t.expectEqual(@as(u32, 6), maxMips(32, 5, 1));
    try t.expectEqual(@as(u32, 10), maxMips(1, 1, 512));
    const i = info2d(30, 14, 3, 5, 0);
    try t.expectEqual(@as(u32, 7), i.mipWidth(2));
    try t.expectEqual(@as(u32, 3), i.mipHeight(2));
    try t.expectEqual(@as(u32, 1), i.mipDepth(2));
    try t.expectEqual(@as(u32, 3), i.layers());
    var vol3 = i;
    vol3.dimension = c.WGPUTextureDimension_3D;
    try t.expectEqual(@as(u32, 1), vol3.layers());
    try t.expectEqual(@as(u32, 3), vol3.depth());
    try t.expectEqual(@as(u32, 1), vol3.mipDepth(4));
}

test "a descriptor with an undefined dimension is 2D" {
    const d: c.WGPUTextureDescriptor = .{ .size = .{ .width = 4, .height = 4, .depthOrArrayLayers = 1 }, .format = c.WGPUTextureFormat_RGBA8Unorm, .mipLevelCount = 1, .sampleCount = 1, .usage = usage_copy_dst };
    try t.expectEqual(@as(c.WGPUTextureDimension, c.WGPUTextureDimension_2D), Info.of(&d).dimension);
}

test "texture descriptors: structural problems are always reported, WebGPU's rules by validating builds" {
    var buf: [256]u8 = undefined;
    const limits = adapter_mod.defaultLimits();
    const props: format.Props = .{};
    const cp = capsOf(&limits, &props, .empty);
    const ok = info2d(16, 16, 1, 5, usage_copy_dst | usage_binding | usage_attachment);
    try t.expect(descriptorProblem(&buf, ok, 0, cp) == null);
    var bad = ok;
    bad.width = 0;
    try t.expectEqualStrings("the size 0x16x1 has a zero dimension", descriptorProblem(&buf, bad, 0, cp).?);
    bad = ok;
    bad.mip_levels = 6;
    try t.expectEqualStrings("the mip level count 6 is not between 1 and 5", descriptorProblem(&buf, bad, 0, cp).?);
    bad.mip_levels = 0;
    try t.expect(descriptorProblem(&buf, bad, 0, cp) != null);
    bad = ok;
    bad.format = c.WGPUTextureFormat_BC1RGBAUnorm;
    try t.expectEqualStrings("the format 50 is not supported by this device", descriptorProblem(&buf, bad, 0, cp).?);
    bad = ok;
    bad.sample_count = 3;
    try t.expectEqualStrings("the sample count 3 is not 1 or 4", descriptorProblem(&buf, bad, 0, cp).?);
    // Vulkan takes a multisampled image of one 2D level and layer, and never as a storage image.
    bad.sample_count = 4;
    try t.expectEqualStrings("a multisampled texture is 2D with one mip level and one layer", descriptorProblem(&buf, bad, 0, cp).?);
    bad.mip_levels = 1;
    bad.depth_or_layers = 2;
    try t.expectEqualStrings("a multisampled texture is 2D with one mip level and one layer", descriptorProblem(&buf, bad, 0, cp).?);
    bad.depth_or_layers = 1;
    try t.expect(descriptorProblem(&buf, bad, 0, cp) == null);
    bad.usage |= usage_storage;
    try t.expectEqualStrings("a multisampled texture cannot be a storage binding", descriptorProblem(&buf, bad, 0, cp).?);
    bad = ok;
    bad.sample_count = 4;
    bad.mip_levels = 1;
    bad.dimension = c.WGPUTextureDimension_3D;
    try t.expectEqualStrings("a multisampled texture is 2D with one mip level and one layer", descriptorProblem(&buf, bad, 0, cp).?);
    bad = ok;
    bad.dimension = 99;
    try t.expectEqualStrings("the dimension is not 1D, 2D or 3D", descriptorProblem(&buf, bad, 0, cp).?);
    try t.expectEqualStrings("view formats are not supported by the port", descriptorProblem(&buf, ok, 1, cp).?);
}

test "texture descriptors: the WebGPU usage, format and dimension rules" {
    if (!errors.validation) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const limits = adapter_mod.defaultLimits();
    const props: format.Props = .{};
    const cp = capsOf(&limits, &props, .empty);
    const base = info2d(16, 16, 1, 1, usage_copy_dst);
    const Case = struct { mutate: *const fn (*Info) void, message: []const u8 };
    const cases = [_]Case{
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.usage = 0;
            }
        }.f, .message = "the usage is empty" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.usage = 1 << 7;
            }
        }.f, .message = "the usage 0x80 has bits that name no texture usage" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.width = 8193;
            }
        }.f, .message = "the size 8193x16 is above maxTextureDimension2D 8192" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.depth_or_layers = 257;
            }
        }.f, .message = "the layer count 257 is above maxTextureArrayLayers 256" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_1D;
                i.height = 2;
            }
        }.f, .message = "a 1D texture has height and depth 1" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_1D;
                i.height = 1;
                i.width = 9000;
            }
        }.f, .message = "the width 9000 is above maxTextureDimension1D 8192" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_1D;
                i.height = 1;
                i.mip_levels = 2;
            }
        }.f, .message = "a 1D texture has one mip level" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_1D;
                i.height = 1;
                i.usage = usage_attachment;
            }
        }.f, .message = "a 1D texture cannot be a render attachment" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_1D;
                i.height = 1;
                i.format = c.WGPUTextureFormat_Depth16Unorm;
            }
        }.f, .message = "a 1D texture cannot have a depth or stencil format" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_3D;
                i.depth_or_layers = 2049;
            }
        }.f, .message = "the size 16x16x2049 is above maxTextureDimension3D 2048" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.dimension = c.WGPUTextureDimension_3D;
                i.format = c.WGPUTextureFormat_Depth32Float;
            }
        }.f, .message = "a 3D texture cannot have a depth or stencil format" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.format = c.WGPUTextureFormat_R8Snorm;
                i.usage = usage_attachment;
            }
        }.f, .message = "the format r8snorm cannot be a render attachment" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.format = c.WGPUTextureFormat_RGBA8UnormSrgb;
                i.usage = usage_storage;
            }
        }.f, .message = "the format rgba8unorm-srgb cannot be a storage binding on this device" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.format = c.WGPUTextureFormat_R8Unorm;
                i.usage = usage_storage;
            }
        }.f, .message = "the format r8unorm cannot be a storage binding on this device" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.format = c.WGPUTextureFormat_Depth32FloatStencil8;
            }
        }.f, .message = "the format depth32float-stencil8 needs a feature the device was not created with" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.sample_count = 4;
            }
        }.f, .message = "a multisampled texture is a render attachment" },
        .{ .mutate = struct {
            fn f(i: *Info) void {
                i.sample_count = 4;
                i.usage = usage_attachment;
                i.format = c.WGPUTextureFormat_R8Snorm;
            }
        }.f, .message = "the format r8snorm cannot be multisampled" },
    };
    for (cases) |cs| {
        var i = base;
        cs.mutate(&i);
        try t.expectEqualStrings(cs.message, descriptorProblem(&buf, i, 0, cp) orelse "no problem");
    }
    // the same rules, satisfied
    var storage = base;
    storage.usage = usage_storage | usage_copy_src;
    storage.format = c.WGPUTextureFormat_R32Float;
    try t.expect(descriptorProblem(&buf, storage, 0, cp) == null);
    var bgra = base;
    bgra.format = c.WGPUTextureFormat_BGRA8Unorm;
    bgra.usage = usage_storage;
    try t.expect(descriptorProblem(&buf, bgra, 0, cp) != null);
    try t.expect(descriptorProblem(&buf, bgra, 0, capsOf(&limits, &props, adapter_mod.FeatureSet.initOne(.bgra8_unorm_storage))) == null);
    var d32s8 = base;
    d32s8.format = c.WGPUTextureFormat_Depth32FloatStencil8;
    try t.expect(descriptorProblem(&buf, d32s8, 0, capsOf(&limits, &props, adapter_mod.FeatureSet.initOne(.depth32_float_stencil8))) == null);
}

test "a device that cannot do what the usage asks for says so" {
    if (!errors.validation) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const limits = adapter_mod.defaultLimits();
    var props: format.Props = .{};
    props.set(vc.VK_FORMAT_R8G8B8A8_UNORM, vc.VK_FORMAT_FEATURE_TRANSFER_SRC_BIT | vc.VK_FORMAT_FEATURE_TRANSFER_DST_BIT | vc.VK_FORMAT_FEATURE_COLOR_ATTACHMENT_BIT);
    const cp = capsOf(&limits, &props, .empty);
    try t.expectEqualStrings("this device cannot use rgba8unorm for sampling", descriptorProblem(&buf, info2d(4, 4, 1, 1, usage_binding), 0, cp).?);
    try t.expect(descriptorProblem(&buf, info2d(4, 4, 1, 1, usage_attachment), 0, cp) == null);
}

test "four samples need the format to multisample in WebGPU and the device to support it for the usage" {
    if (!errors.validation) return error.SkipZigTest;
    var buf: [256]u8 = undefined;
    const limits = adapter_mod.defaultLimits();
    const props: format.Props = .{};
    var i = info2d(4, 4, 1, 1, usage_attachment | usage_binding);
    i.sample_count = 4;
    i.format = c.WGPUTextureFormat_R32Uint;
    try t.expectEqualStrings("the format r32uint cannot be multisampled", descriptorProblem(&buf, i, 0, capsOf(&limits, &props, .empty)).?);
    i.format = c.WGPUTextureFormat_RGBA8Uint;
    try t.expect(descriptorProblem(&buf, i, 0, capsOf(&limits, &props, .empty)) == null);
    var cp = capsOf(&limits, &props, .empty);
    cp.samples.integer_color = vc.VK_SAMPLE_COUNT_1_BIT;
    try t.expectEqualStrings("this device cannot multisample rgba8uint with this usage", descriptorProblem(&buf, i, 0, cp).?);
    i.format = c.WGPUTextureFormat_RGBA8Unorm;
    try t.expect(descriptorProblem(&buf, i, 0, cp) == null);
}

test "a view resolves its undefined fields from the texture" {
    var buf: [256]u8 = undefined;
    const usage = usage_binding | usage_attachment;
    const d: c.WGPUTextureViewDescriptor = .{ .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
    const single = resolveView(&buf, info2d(8, 8, 1, 4, usage), &d).ok;
    try t.expectEqual(@as(c.WGPUTextureViewDimension, c.WGPUTextureViewDimension_2D), single.dimension);
    try t.expectEqual(@as(u32, 4), single.mip_count);
    try t.expectEqual(@as(u32, 1), single.layer_count);
    try t.expectEqual(format.Aspect.all, single.aspect);
    try t.expectEqual(usage, single.usage);
    try t.expectEqual(@as(c.WGPUTextureFormat, c.WGPUTextureFormat_RGBA8Unorm), single.format);
    const array = resolveView(&buf, info2d(8, 8, 5, 1, usage), &d).ok;
    try t.expectEqual(@as(c.WGPUTextureViewDimension, c.WGPUTextureViewDimension_2DArray), array.dimension);
    try t.expectEqual(@as(u32, 5), array.layer_count);
    var one: c.WGPUTextureViewDescriptor = d;
    one.dimension = c.WGPUTextureViewDimension_2D;
    one.baseArrayLayer = 3;
    const layer3 = resolveView(&buf, info2d(8, 8, 5, 1, usage), &one).ok;
    try t.expectEqual(@as(u32, 3), layer3.base_layer);
    try t.expectEqual(@as(u32, 1), layer3.layer_count);
    var cube: c.WGPUTextureViewDescriptor = d;
    cube.dimension = c.WGPUTextureViewDimension_Cube;
    try t.expectEqual(@as(u32, 6), resolveView(&buf, info2d(8, 8, 6, 1, usage), &cube).ok.layer_count);
    var line1 = info2d(8, 1, 1, 1, usage);
    line1.dimension = c.WGPUTextureDimension_1D;
    try t.expectEqual(@as(c.WGPUTextureViewDimension, c.WGPUTextureViewDimension_1D), resolveView(&buf, line1, &d).ok.dimension);
    var vol3 = info2d(8, 8, 4, 1, usage);
    vol3.dimension = c.WGPUTextureDimension_3D;
    const v3 = resolveView(&buf, vol3, &d).ok;
    try t.expectEqual(@as(c.WGPUTextureViewDimension, c.WGPUTextureViewDimension_3D), v3.dimension);
    try t.expectEqual(@as(u32, 1), v3.layer_count);
    var narrower: c.WGPUTextureViewDescriptor = d;
    narrower.usage = usage_binding;
    narrower.baseMipLevel = 1;
    const mips = resolveView(&buf, info2d(8, 8, 1, 4, usage), &narrower).ok;
    try t.expectEqual(@as(u32, 3), mips.mip_count);
    try t.expectEqual(usage_binding, mips.usage);
}

test "a view's ranges, aspect and dimension are checked against its texture" {
    var buf: [256]u8 = undefined;
    const usage = usage_binding | usage_attachment;
    const base: c.WGPUTextureViewDescriptor = .{ .mipLevelCount = undefined_u32, .arrayLayerCount = undefined_u32 };
    const tex = info2d(8, 8, 4, 3, usage);
    const Case = struct { mutate: *const fn (*c.WGPUTextureViewDescriptor) void, message: []const u8 };
    const always = [_]Case{
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.baseMipLevel = 3;
            }
        }.f, .message = "the mip range 3+0 is not inside the texture's 3 levels" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.baseMipLevel = 1;
                d.mipLevelCount = 3;
            }
        }.f, .message = "the mip range 1+3 is not inside the texture's 3 levels" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.baseArrayLayer = 4;
            }
        }.f, .message = "the layer range 4+0 is not inside the texture's 4 layers" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.baseArrayLayer = 2;
                d.arrayLayerCount = 3;
            }
        }.f, .message = "the layer range 2+3 is not inside the texture's 4 layers" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.format = c.WGPUTextureFormat_BGRA8Unorm;
            }
        }.f, .message = "the view's format differs from the texture's, and the port has no view formats" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.aspect = c.WGPUTextureAspect_DepthOnly;
            }
        }.f, .message = "the format has no such aspect" },
    };
    for (always) |cs| {
        var d = base;
        cs.mutate(&d);
        try t.expectEqualStrings(cs.message, resolveView(&buf, tex, &d).problem);
    }
    if (!errors.validation) return;
    const rules = [_]Case{
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.dimension = c.WGPUTextureViewDimension_3D;
            }
        }.f, .message = "the view's dimension does not fit the texture's" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.dimension = c.WGPUTextureViewDimension_2D;
                d.arrayLayerCount = 2;
            }
        }.f, .message = "a 1D, 2D or 3D view has one array layer" },
        .{ .mutate = struct {
            fn f(d: *c.WGPUTextureViewDescriptor) void {
                d.usage = usage_copy_src;
            }
        }.f, .message = "the view's usage is not a subset of the texture's" },
    };
    for (rules) |cs| {
        var d = base;
        cs.mutate(&d);
        try t.expectEqualStrings(cs.message, resolveView(&buf, tex, &d).problem);
    }
    // cube views need a square texture with six layers (or a multiple of six for an array)
    var cube = base;
    cube.dimension = c.WGPUTextureViewDimension_Cube;
    try t.expectEqualStrings("a cube view has six layers of a square texture", resolveView(&buf, info2d(8, 4, 6, 1, usage), &cube).problem);
    try t.expectEqualStrings("a cube view has six layers of a square texture", resolveView(&buf, info2d(8, 8, 6, 1, usage), &.{ .dimension = c.WGPUTextureViewDimension_Cube, .arrayLayerCount = 3, .mipLevelCount = undefined_u32 }).problem);
    var cube_array = base;
    cube_array.dimension = c.WGPUTextureViewDimension_CubeArray;
    cube_array.arrayLayerCount = 4;
    try t.expectEqualStrings("a cube array view has a multiple of six layers of a square texture", resolveView(&buf, info2d(8, 8, 6, 1, usage), &cube_array).problem);
    var ms = tex;
    ms.sample_count = 4;
    var arr = base;
    arr.dimension = c.WGPUTextureViewDimension_2DArray;
    try t.expectEqualStrings("a multisampled texture only has 2D views", resolveView(&buf, ms, &arr).problem);
    var unknown = tex;
    unknown.format = c.WGPUTextureFormat_BC1RGBAUnorm;
    try t.expectEqualStrings("the texture's format is unknown", resolveView(&buf, unknown, &base).problem);
    var cube_ok = base;
    cube_ok.dimension = c.WGPUTextureViewDimension_CubeArray;
    cube_ok.arrayLayerCount = 6;
    try t.expectEqual(@as(u32, 6), resolveView(&buf, info2d(8, 8, 6, 1, usage), &cube_ok).ok.layer_count);
}

test "view types, image usage and image create info" {
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_1D), vkViewType(c.WGPUTextureViewDimension_1D));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D), vkViewType(c.WGPUTextureViewDimension_2D));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY), vkViewType(c.WGPUTextureViewDimension_2DArray));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_CUBE), vkViewType(c.WGPUTextureViewDimension_Cube));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_CUBE_ARRAY), vkViewType(c.WGPUTextureViewDimension_CubeArray));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_3D), vkViewType(c.WGPUTextureViewDimension_3D));
    const props: format.Props = .{};
    const color = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &props).?;
    const depth = format.resolve(c.WGPUTextureFormat_Depth32Float, &props).?;
    // Every image is a transfer destination, for zero-init.
    try t.expectEqual(@as(vc.VkImageUsageFlags, vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT), vkUsage(usage_copy_dst, color));
    try t.expectEqual(@as(vc.VkImageUsageFlags, vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_TRANSFER_SRC_BIT | vc.VK_IMAGE_USAGE_SAMPLED_BIT | vc.VK_IMAGE_USAGE_STORAGE_BIT | vc.VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT), vkUsage(known_usage, color));
    try t.expectEqual(@as(vc.VkImageUsageFlags, vc.VK_IMAGE_USAGE_TRANSFER_DST_BIT | vc.VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT), vkUsage(usage_attachment, depth));
    var cube = info2d(8, 8, 6, 2, usage_binding);
    const ci = imageInfo(cube, color);
    try t.expectEqual(@as(vc.VkImageType, vc.VK_IMAGE_TYPE_2D), ci.imageType);
    try t.expectEqual(@as(u32, 6), ci.arrayLayers);
    try t.expectEqual(@as(u32, 1), ci.extent.depth);
    try t.expectEqual(@as(vc.VkImageCreateFlags, vc.VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT), ci.flags);
    try t.expectEqual(@as(u32, 2), ci.mipLevels);
    cube.width = 9;
    try t.expectEqual(@as(vc.VkImageCreateFlags, 0), imageInfo(cube, color).flags);
    cube.dimension = c.WGPUTextureDimension_3D;
    cube.depth_or_layers = 5;
    const v3 = imageInfo(cube, color);
    try t.expectEqual(@as(vc.VkImageType, vc.VK_IMAGE_TYPE_3D), v3.imageType);
    try t.expectEqual(@as(u32, 5), v3.extent.depth);
    try t.expectEqual(@as(u32, 1), v3.arrayLayers);
    cube.dimension = c.WGPUTextureDimension_1D;
    try t.expectEqual(@as(vc.VkImageType, vc.VK_IMAGE_TYPE_1D), imageInfo(cube, color).imageType);
}

test "the bytes a copy needs follow the spec's formula" {
    const l: DataLayout = .{ .offset = 0, .bytes_per_row = 256, .rows_per_image = 4 };
    try t.expectEqual(@as(u64, 256 * 3), requiredBytes(l, 4, .{ .x = 0, .y = 4, .z = 1 })); // an empty width still strides over its rows
    try t.expectEqual(@as(u64, 512), requiredBytes(l, 4, .{ .x = 0, .y = 3, .z = 1 }));
    try t.expectEqual(@as(u64, 0), requiredBytes(l, 4, .{ .x = 4, .y = 0, .z = 1 }));
    try t.expectEqual(@as(u64, 16), requiredBytes(l, 4, .{ .x = 4, .y = 1, .z = 1 }));
    try t.expectEqual(@as(u64, 256 * 2 + 16), requiredBytes(l, 4, .{ .x = 4, .y = 3, .z = 1 }));
    try t.expectEqual(@as(u64, 256 * 4 * 2 + 256 * 2 + 16), requiredBytes(l, 4, .{ .x = 4, .y = 3, .z = 3 }));
    // undefined strides are tightly packed
    const tight: DataLayout = .{ .offset = 99, .bytes_per_row = undefined_u32, .rows_per_image = undefined_u32 };
    try t.expectEqual(@as(u64, 4 * 5 * 3), requiredBytes(tight, 4, .{ .x = 5, .y = 3, .z = 1 }));
    // and it saturates rather than overflowing
    const huge: DataLayout = .{ .offset = 0, .bytes_per_row = undefined_u32 - 1, .rows_per_image = undefined_u32 - 1 };
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), requiredBytes(huge, 16, .{ .x = 1, .y = 1 << 30, .z = 1 << 30 }));
    const fat: DataLayout = .{ .offset = 0, .bytes_per_row = undefined_u32 - 1, .rows_per_image = 1 << 31 };
    try t.expectEqual(@as(u64, std.math.maxInt(u64)), requiredBytes(fat, 16, .{ .x = 1, .y = 2, .z = 1 << 31 }));
}

test "buffer data layouts: strides, alignment and size" {
    var buf: [256]u8 = undefined;
    const e1: Triple = .{ .x = 4, .y = 1, .z = 1 };
    const rows: Triple = .{ .x = 4, .y = 3, .z = 1 };
    const images: Triple = .{ .x = 4, .y = 3, .z = 2 };
    const undefined_layout: DataLayout = .{ .offset = 0, .bytes_per_row = undefined_u32, .rows_per_image = undefined_u32 };
    try t.expect(layoutProblem(&buf, undefined_layout, 4, e1, 16, 256) == null);
    try t.expectEqualStrings("bytesPerRow is needed to copy more than one row", layoutProblem(&buf, undefined_layout, 4, rows, 1000, 256).?);
    var row_only = undefined_layout;
    row_only.bytes_per_row = 256;
    try t.expectEqualStrings("bytesPerRow and rowsPerImage are needed to copy more than one image", layoutProblem(&buf, row_only, 4, images, 10000, 256).?);
    var small = row_only;
    small.bytes_per_row = 8;
    try t.expectEqualStrings("bytesPerRow 8 is smaller than a row of the copy (16 bytes)", layoutProblem(&buf, small, 4, rows, 1000, 1).?);
    var few_rows = row_only;
    few_rows.rows_per_image = 2;
    try t.expectEqualStrings("rowsPerImage 2 is smaller than the copy's 3 rows", layoutProblem(&buf, few_rows, 4, rows, 10000, 256).?);
    var unaligned = row_only;
    unaligned.bytes_per_row = 20;
    if (errors.validation) try t.expectEqualStrings("bytesPerRow 20 is not a multiple of 256", layoutProblem(&buf, unaligned, 4, rows, 10000, 256).?);
    try t.expect(layoutProblem(&buf, unaligned, 4, rows, 10000, 1) == null);
    try t.expectEqualStrings("the copy needs 528 bytes at offset 0 but there are 527", layoutProblem(&buf, row_only, 4, rows, 527, 256).?);
    try t.expect(layoutProblem(&buf, row_only, 4, rows, 528, 256) == null);
    var offset = row_only;
    offset.offset = 100;
    try t.expectEqualStrings("the copy needs 528 bytes at offset 100 but there are 600", layoutProblem(&buf, offset, 4, rows, 600, 256).?);
    offset.offset = 700;
    try t.expect(layoutProblem(&buf, offset, 4, .{ .x = 0, .y = 0, .z = 0 }, 600, 256) != null); // even an empty copy starts inside the data
}

test "copy ranges are checked against the mip level's size, in layers for 2D and slices for 3D" {
    var buf: [256]u8 = undefined;
    const i = info2d(16, 8, 3, 3, 0);
    const region = struct {
        fn at(mip: u32, x: u32, y: u32, z: u32) TexelRegion {
            return .{ .mip = mip, .origin = .{ .x = x, .y = y, .z = z }, .aspect = .all };
        }
    }.at;
    try t.expect(rangeProblem(&buf, i, region(0, 0, 0, 0), .{ .x = 16, .y = 8, .z = 3 }) == null);
    try t.expect(rangeProblem(&buf, i, region(1, 4, 2, 2), .{ .x = 4, .y = 2, .z = 1 }) == null);
    try t.expectEqualStrings("mip level 3 is not one of the texture's 3", rangeProblem(&buf, i, region(3, 0, 0, 0), .{ .x = 1, .y = 1, .z = 1 }).?);
    try t.expectEqualStrings("the copy of 5x2x1 at (4,2,2) is outside the mip level's 8x4x3", rangeProblem(&buf, i, region(1, 4, 2, 2), .{ .x = 5, .y = 2, .z = 1 }).?);
    try t.expect(rangeProblem(&buf, i, region(0, 0, 0, 2), .{ .x = 1, .y = 1, .z = 2 }) != null);
    try t.expect(rangeProblem(&buf, i, region(0, 0xFFFF_FFFF, 0, 0), .{ .x = 2, .y = 1, .z = 1 }) != null); // no wraparound
    var vol = i;
    vol.dimension = c.WGPUTextureDimension_3D;
    vol.depth_or_layers = 8;
    try t.expect(rangeProblem(&buf, vol, region(0, 0, 0, 4), .{ .x = 1, .y = 1, .z = 4 }) == null);
    try t.expect(rangeProblem(&buf, vol, region(1, 0, 0, 3), .{ .x = 1, .y = 1, .z = 2 }) != null); // mip 1 has depth 4
}

test "regions of one texture overlap when the mip is shared and the layers or slices meet" {
    const r = struct {
        fn at(mip: u32, z: u32) TexelRegion {
            return .{ .mip = mip, .origin = .{ .z = z }, .aspect = .all };
        }
    }.at;
    const e = struct {
        fn z(n: u32) Triple {
            return .{ .x = 1, .y = 1, .z = n };
        }
    }.z;
    try t.expect(overlaps(false, r(0, 0), e(2), r(0, 1), e(2)));
    try t.expect(overlaps(false, r(0, 1), e(1), r(0, 1), e(1)));
    try t.expect(!overlaps(false, r(0, 0), e(1), r(0, 1), e(1)));
    try t.expect(!overlaps(false, r(0, 0), e(5), r(1, 0), e(5)));
    try t.expect(!overlaps(false, r(2, 3), e(2), r(2, 0), e(3)));
    try t.expect(overlaps(true, r(0, 0), e(1), r(0, 3), e(1))); // the subresource of a 3D texture is the whole mip
    try t.expect(!overlaps(true, r(0, 0), e(1), r(1, 0), e(1)));
}

test "buffer-image regions: layers for 2D, slices for 3D, a stencil aspect on a combined image" {
    const props: format.Props = .{};
    const rgba = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &props).?;
    const flat = bufferImageRegion(info2d(8, 8, 4, 2, 0), rgba, .{ .mip = 1, .origin = .{ .x = 1, .y = 2, .z = 1 }, .aspect = .all }, .{ .x = 3, .y = 2, .z = 2 }, 64, 64, 16);
    try t.expectEqual(@as(u64, 64), flat.bufferOffset);
    try t.expectEqual(@as(u32, 64), flat.bufferRowLength);
    try t.expectEqual(@as(u32, 16), flat.bufferImageHeight);
    try t.expectEqual(@as(u32, 1), flat.imageSubresource.mipLevel);
    try t.expectEqual(@as(u32, 1), flat.imageSubresource.baseArrayLayer);
    try t.expectEqual(@as(u32, 2), flat.imageSubresource.layerCount);
    try t.expectEqual(@as(i32, 0), flat.imageOffset.z);
    try t.expectEqual(@as(u32, 1), flat.imageExtent.depth);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_COLOR_BIT), flat.imageSubresource.aspectMask);
    var vol = info2d(8, 8, 4, 1, 0);
    vol.dimension = c.WGPUTextureDimension_3D;
    const deep = bufferImageRegion(vol, rgba, .{ .mip = 0, .origin = .{ .z = 1 }, .aspect = .all }, .{ .x = 1, .y = 1, .z = 3 }, 0, 0, 0);
    try t.expectEqual(@as(i32, 1), deep.imageOffset.z);
    try t.expectEqual(@as(u32, 3), deep.imageExtent.depth);
    try t.expectEqual(@as(u32, 0), deep.imageSubresource.baseArrayLayer);
    try t.expectEqual(@as(u32, 1), deep.imageSubresource.layerCount);
    var no_s8: format.Props = .{};
    no_s8.set(vc.VK_FORMAT_S8_UINT, 0);
    const stencil = format.resolve(c.WGPUTextureFormat_Stencil8, &no_s8).?;
    const s = bufferImageRegion(info2d(4, 4, 1, 1, 0), stencil, .{ .mip = 0, .origin = .{}, .aspect = .stencil }, .{ .x = 4, .y = 4, .z = 1 }, 0, 4, 4);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), s.imageSubresource.aspectMask);
}
