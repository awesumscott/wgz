//! Vulkan's half of textures and views (`docs/design/d3d12-backend.md`, "Core and backends"): the `VkImage` and its memory, the
//! `VkImageView`, the image and view create infos of a texture's info, the layout sampled bindings use, the aspect masks the
//! copies and clears name, and the region of a buffer-image copy.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const alloc = @import("../alloc.zig");
const format = @import("../format.zig");
const texture = @import("../texture.zig");
const vk_format = @import("format.zig");

const vc = vk.c;
const Info = texture.Info;

const usage_copy_src: u64 = c.WGPUTextureUsage_CopySrc;
const usage_copy_dst: u64 = c.WGPUTextureUsage_CopyDst;
const usage_binding: u64 = c.WGPUTextureUsage_TextureBinding;
const usage_storage: u64 = c.WGPUTextureUsage_StorageBinding;
const usage_attachment: u64 = c.WGPUTextureUsage_RenderAttachment;

/// A Vulkan image and the memory it is bound to: none for a swapchain's image, which the swapchain owns.
pub const Texture = struct {
    image: vc.VkImage,
    allocation: ?alloc.Allocation = null,

    /// Whether the device made the image (and frees it), as opposed to a swapchain image it only names.
    pub fn owned(self: *const Texture) bool {
        return self.allocation != null;
    }
};

/// A Vulkan image view.
pub const TextureView = struct {
    handle: vc.VkImageView,
};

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

/// The layout sampled bindings of a texture of `usage` use (`vulkan/sync.zig`, `scopeLayout`): `GENERAL` when the texture can be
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
        .format = vk_format.vkFormat(r),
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

/// The `VkImageViewCreateInfo` of a view of `info` on `image`, an image of `r`.
pub fn viewInfo(image: vc.VkImage, info: texture.ViewInfo, r: format.Resolved) vc.VkImageViewCreateInfo {
    return .{
        .sType = vc.VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        .image = image,
        .viewType = vkViewType(info.dimension),
        .format = vk_format.vkFormat(r),
        .subresourceRange = .{
            .aspectMask = vk_format.aspectMask(r, info.aspect),
            .baseMipLevel = info.base_mip,
            .levelCount = info.mip_count,
            .baseArrayLayer = info.base_layer,
            .layerCount = info.layer_count,
        },
    };
}

/// The Vulkan aspects of an image of `r`.
pub fn imageAspects(r: format.Resolved) vc.VkImageAspectFlags {
    return vk_format.imageAspects(r);
}

/// The Vulkan aspect mask of the aspect index of a `Texture.Run` on a texture of `r` that tracks `aspect_count` aspects.
pub fn runAspectMask(r: format.Resolved, aspect_count: u8, aspect_index: u8) vc.VkImageAspectFlags {
    if (aspect_count == 1) return imageAspects(r);
    return if (aspect_index == 0) vc.VK_IMAGE_ASPECT_DEPTH_BIT else vc.VK_IMAGE_ASPECT_STENCIL_BIT;
}

/// The Vulkan region of a copy between a buffer and a texture. `row_texels` and `image_rows` are the buffer's `bytesPerRow`
/// expressed in texels and its `rowsPerImage` (zero meaning tightly packed).
pub fn bufferImageRegion(info: Info, r: format.Resolved, region: texture.TexelRegion, extent: texture.Triple, offset: u64, row_texels: u32, image_rows: u32) vc.VkBufferImageCopy {
    const is_3d = info.dimension == c.WGPUTextureDimension_3D;
    return .{
        .bufferOffset = offset,
        .bufferRowLength = row_texels,
        .bufferImageHeight = image_rows,
        .imageSubresource = .{ .aspectMask = vk_format.aspectMask(r, region.aspect), .mipLevel = region.mip, .baseArrayLayer = if (is_3d) 0 else region.origin.z, .layerCount = if (is_3d) 1 else extent.z },
        .imageOffset = .{ .x = @intCast(region.origin.x), .y = @intCast(region.origin.y), .z = if (is_3d) @intCast(region.origin.z) else 0 },
        .imageExtent = .{ .width = extent.x, .height = extent.y, .depth = if (is_3d) extent.z else 1 },
    };
}

// ---------------------------------------------------------------- tests

const t = std.testing;
const known_usage: u64 = usage_copy_src | usage_copy_dst | usage_binding | usage_storage | usage_attachment;

fn info2d(w: u32, h: u32, layers: u32, mips: u32, usage: u64) Info {
    return .{ .dimension = c.WGPUTextureDimension_2D, .width = w, .height = h, .depth_or_layers = layers, .mip_levels = mips, .sample_count = 1, .format = c.WGPUTextureFormat_RGBA8Unorm, .usage = usage };
}

test "sampled bindings use GENERAL on textures that can be attachments or storage, the read-only layout otherwise" {
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL), sampledLayout(usage_binding | usage_copy_dst | usage_copy_src));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), sampledLayout(usage_binding | usage_attachment));
    try t.expectEqual(@as(vc.VkImageLayout, vc.VK_IMAGE_LAYOUT_GENERAL), sampledLayout(usage_binding | usage_storage));
}

test "view types, image usage and image create info" {
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_1D), vkViewType(c.WGPUTextureViewDimension_1D));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D), vkViewType(c.WGPUTextureViewDimension_2D));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY), vkViewType(c.WGPUTextureViewDimension_2DArray));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_CUBE), vkViewType(c.WGPUTextureViewDimension_Cube));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_CUBE_ARRAY), vkViewType(c.WGPUTextureViewDimension_CubeArray));
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_3D), vkViewType(c.WGPUTextureViewDimension_3D));
    const props = vk_format.formatsOf(&.{}, .{});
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

test "a view's create info names its subresources, and a run's aspect mask is its aspect of a combined format" {
    const props = vk_format.formatsOf(&.{}, .{});
    const color = format.resolve(c.WGPUTextureFormat_RGBA8Unorm, &props).?;
    const ds = format.resolve(c.WGPUTextureFormat_Depth24PlusStencil8, &props).?;
    const view: texture.ViewInfo = .{ .format = c.WGPUTextureFormat_RGBA8Unorm, .dimension = c.WGPUTextureViewDimension_2DArray, .base_mip = 1, .mip_count = 2, .base_layer = 3, .layer_count = 4, .aspect = .all, .usage = usage_binding };
    const vi = viewInfo(null, view, color);
    try t.expectEqual(@as(vc.VkImageViewType, vc.VK_IMAGE_VIEW_TYPE_2D_ARRAY), vi.viewType);
    try t.expectEqual(vk_format.vkFormat(color), vi.format);
    try t.expectEqual(@as(u32, 1), vi.subresourceRange.baseMipLevel);
    try t.expectEqual(@as(u32, 2), vi.subresourceRange.levelCount);
    try t.expectEqual(@as(u32, 3), vi.subresourceRange.baseArrayLayer);
    try t.expectEqual(@as(u32, 4), vi.subresourceRange.layerCount);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_COLOR_BIT), vi.subresourceRange.aspectMask);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_COLOR_BIT), runAspectMask(color, 1, 0));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_DEPTH_BIT), runAspectMask(ds, 2, 0));
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), runAspectMask(ds, 2, 1));
    try t.expectEqual(imageAspects(ds), runAspectMask(ds, 1, 0));
    try t.expect((Texture{ .image = null }).owned() == false);
}

test "buffer-image regions: layers for 2D, slices for 3D, a stencil aspect on a combined image" {
    const props = vk_format.formatsOf(&.{}, .{});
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
    var no_s8_props: vk_format.Props = .{};
    no_s8_props.set(vc.VK_FORMAT_S8_UINT, 0);
    const no_s8 = vk_format.formatsOf(&no_s8_props, .{});
    const stencil = format.resolve(c.WGPUTextureFormat_Stencil8, &no_s8).?;
    const s = bufferImageRegion(info2d(4, 4, 1, 1, 0), stencil, .{ .mip = 0, .origin = .{}, .aspect = .stencil }, .{ .x = 4, .y = 4, .z = 1 }, 0, 4, 4);
    try t.expectEqual(@as(vc.VkImageAspectFlags, vc.VK_IMAGE_ASPECT_STENCIL_BIT), s.imageSubresource.aspectMask);
}
