//! Vulkan's half of bind group layouts and pipeline layouts (`docs/design/d3d12-backend.md`, "Core and backends"): the descriptor
//! type of each binding kind, the shader stages of a visibility, and the `VkDescriptorSetLayout` and `VkPipelineLayout` of valid
//! entries.
const std = @import("std");
const c = @import("c");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const layout = @import("../layout.zig");
const vk_device = @import("device.zig");

const vc = vk.c;
const Device = vk_device.Device;

/// A `VkDescriptorSetLayout`.
pub const BindGroupLayout = struct {
    handle: vc.VkDescriptorSetLayout,
};

/// A `VkPipelineLayout`.
pub const PipelineLayout = struct {
    handle: vc.VkPipelineLayout,
};

/// The Vulkan descriptor type of a binding kind.
pub fn descriptorType(b: layout.Binding) vc.VkDescriptorType {
    return switch (b) {
        .buffer => |x| if (x.kind == .uniform) vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER else vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
        .sampler => vc.VK_DESCRIPTOR_TYPE_SAMPLER,
        .texture => vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE,
        .storage_texture => vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE,
    };
}

/// The Vulkan stages of `WGPUShaderStage` bits.
pub fn stageFlags(visibility: u64) vc.VkShaderStageFlags {
    var f: vc.VkShaderStageFlags = 0;
    if (visibility & c.WGPUShaderStage_Vertex != 0) f |= vc.VK_SHADER_STAGE_VERTEX_BIT;
    if (visibility & c.WGPUShaderStage_Fragment != 0) f |= vc.VK_SHADER_STAGE_FRAGMENT_BIT;
    if (visibility & c.WGPUShaderStage_Compute != 0) f |= vc.VK_SHADER_STAGE_COMPUTE_BIT;
    return f;
}

/// The set layout of `entries` (sorted and valid).
pub fn createBindGroupLayout(dev: *Device, entries: []const layout.Entry) (hal.Error || error{OutOfMemory})!BindGroupLayout {
    const bindings = try dev.gpa.alloc(vc.VkDescriptorSetLayoutBinding, entries.len);
    defer dev.gpa.free(bindings);
    for (entries, bindings) |e, *b| b.* = .{ .binding = e.binding, .descriptorType = descriptorType(e.kind), .descriptorCount = e.count, .stageFlags = stageFlags(e.visibility) };
    const info: vc.VkDescriptorSetLayoutCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
        .bindingCount = @intCast(bindings.len),
        .pBindings = bindings.ptr,
    };
    var handle: vc.VkDescriptorSetLayout = null;
    try vk.call(dev.fns.vkCreateDescriptorSetLayout, .{ dev.handle, &info, null, &handle });
    return .{ .handle = handle };
}

/// Destroys a set layout.
pub fn destroyBindGroupLayout(dev: *Device, l: BindGroupLayout) void {
    dev.fns.vkDestroyDescriptorSetLayout.?(dev.handle, l.handle, null);
}

/// The stages a push constant range of immediates is for, and that `vkCmdPushConstants` names: every stage a pipeline can have,
/// so that one range serves render and compute pipelines alike.
pub const immediate_stages: vc.VkShaderStageFlags = vc.VK_SHADER_STAGE_VERTEX_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT | vc.VK_SHADER_STAGE_COMPUTE_BIT;

/// The pipeline layout of `groups` (valid), the set layouts in group order, with a push constant range of `immediate_size` bytes
/// from 0 for `immediate_stages` when there are immediates.
pub fn createPipelineLayout(dev: *Device, groups: []const *layout.BindGroupLayout, immediate_size: u32) (hal.Error || error{OutOfMemory})!PipelineLayout {
    const sets = try dev.gpa.alloc(vc.VkDescriptorSetLayout, groups.len);
    defer dev.gpa.free(sets);
    for (groups, sets) |g, *s| s.* = g.hal.?.vulkan.handle;
    const range: vc.VkPushConstantRange = .{ .stageFlags = immediate_stages, .offset = 0, .size = immediate_size };
    const info: vc.VkPipelineLayoutCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO,
        .setLayoutCount = @intCast(sets.len),
        .pSetLayouts = sets.ptr,
        .pushConstantRangeCount = @intFromBool(immediate_size != 0),
        .pPushConstantRanges = &range,
    };
    var handle: vc.VkPipelineLayout = null;
    try vk.call(dev.fns.vkCreatePipelineLayout, .{ dev.handle, &info, null, &handle });
    return .{ .handle = handle };
}

/// Destroys a pipeline layout.
pub fn destroyPipelineLayout(dev: *Device, l: PipelineLayout) void {
    dev.fns.vkDestroyPipelineLayout.?(dev.handle, l.handle, null);
}

const testing = std.testing;

test "descriptor types and stages follow the binding kinds and the visibility" {
    const kinds = [_]layout.Binding{
        .{ .buffer = .{ .kind = .uniform, .min_size = 0 } },
        .{ .buffer = .{ .kind = .storage, .min_size = 0 } },
        .{ .buffer = .{ .kind = .read_only_storage, .min_size = 0 } },
        .{ .sampler = .filtering },
        .{ .texture = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } },
        .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } },
    };
    const types = [_]vc.VkDescriptorType{ vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, vc.VK_DESCRIPTOR_TYPE_SAMPLER, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE };
    for (kinds, types) |k, want| try testing.expectEqual(want, descriptorType(k));
    const all: u64 = c.WGPUShaderStage_Vertex | c.WGPUShaderStage_Fragment | c.WGPUShaderStage_Compute;
    try testing.expectEqual(@as(vc.VkShaderStageFlags, vc.VK_SHADER_STAGE_VERTEX_BIT | vc.VK_SHADER_STAGE_FRAGMENT_BIT | vc.VK_SHADER_STAGE_COMPUTE_BIT), stageFlags(all));
    try testing.expectEqual(@as(vc.VkShaderStageFlags, 0), stageFlags(0));
}
