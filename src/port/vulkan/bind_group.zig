//! Vulkan's half of bind groups (`docs/design/d3d12-backend.md`, "Core and backends"): a group is one `VkDescriptorSet` written when
//! the group is made. Sets come from pools created with `FREE_DESCRIPTOR_SET`, which the device keeps in `Pools`: the accounting is
//! the port's own (a set takes one of the pool's sets and its descriptors of each type), so a set is only asked of a pool with
//! room, and a pool is added when none has. A set goes back when its group is destroyed, which is when nothing can still use it.
//! Empty pools stay until the device is destroyed. A sampled view's descriptor names the layout its texture samples in
//! (`vulkan/texture.zig`, `sampledLayout`) and a storage view's `GENERAL`. Every call here is made under the device mutex but
//! `scratch`, whose arrays are allocated before it.
const std = @import("std");
const vk = @import("../vk.zig");
const hal = @import("../hal.zig");
const layout = @import("../layout.zig");
const bind_group = @import("../bind_group.zig");
const vk_device = @import("device.zig");
const vk_layout = @import("layout.zig");
const vk_texture = @import("texture.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = vk_device.Device;
const Counts = layout.Counts;

/// One descriptor pool and what is left in it.
pub const Pool = struct {
    handle: vc.VkDescriptorPool,
    sets: u32,
    left: Counts,
    /// Set when Vulkan refused a set the counts had room for (`FRAGMENTED_POOL`); cleared when a set comes back.
    refused: bool = false,

    /// Whether one more set of `need` descriptors fits.
    pub fn fits(self: *const Pool, need: Counts) bool {
        if (self.sets == 0 or self.refused) return false;
        for (self.left, need) |have, want| if (have < want) return false;
        return true;
    }
};

/// What a pool made as the `made`th (counting from 0) holds, given the first set `need` it must take: pools double in size up to
/// 1024 sets, with four descriptors of each type per set, and always room for `need`.
pub fn geometry(made: usize, need: Counts) struct { sets: u32, counts: Counts } {
    const sets: u32 = @min(@as(u32, 32) << @intCast(@min(made, 5)), 1024);
    var counts: Counts = undefined;
    for (&counts, need) |*n, want| n.* = @max(sets * 4, want);
    return .{ .sets = sets, .counts = counts };
}

/// The device's descriptor pools.
pub const Pools = struct {
    list: std.ArrayList(Pool) = .empty,

    /// The newest pool with room for a set of `need`, or null.
    pub fn find(self: *const Pools, need: Counts) ?usize {
        var i = self.list.items.len;
        while (i > 0) {
            i -= 1;
            if (self.list.items[i].fits(need)) return i;
        }
        return null;
    }

    /// Takes a set of `need` descriptors out of pool `index`.
    pub fn take(self: *Pools, index: usize, need: Counts) void {
        const p = &self.list.items[index];
        p.sets -= 1;
        for (&p.left, need) |*have, n| have.* -= n;
    }

    /// Puts a set of `need` descriptors back into pool `index`.
    pub fn give(self: *Pools, index: usize, need: Counts) void {
        const p = &self.list.items[index];
        p.sets += 1;
        p.refused = false;
        for (&p.left, need) |*have, n| have.* += n;
    }

    /// Destroys every pool, and with them the sets still in them.
    pub fn deinit(self: *Pools, dev: *Device) void {
        for (self.list.items) |p| dev.fns.vkDestroyDescriptorPool.?(dev.handle, p.handle, null);
        self.list.deinit(dev.gpa);
    }
};

/// A group's set and the pool it came from.
pub const BindGroup = struct { set: vc.VkDescriptorSet, pool: usize };

/// Adds a pool that has room for a set of `need`.
fn addPool(dev: *Device, need: Counts) hal.Error!usize {
    const pools = &dev.pools;
    pools.list.ensureUnusedCapacity(dev.gpa, 1) catch return error.OutOfHostMemory;
    const g = geometry(pools.list.items.len, need);
    var sizes: [5]vc.VkDescriptorPoolSize = undefined;
    const types = [5]vc.VkDescriptorType{ vc.VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER, vc.VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, vc.VK_DESCRIPTOR_TYPE_SAMPLER, vc.VK_DESCRIPTOR_TYPE_SAMPLED_IMAGE, vc.VK_DESCRIPTOR_TYPE_STORAGE_IMAGE };
    for (&sizes, types, g.counts) |*s, t, n| s.* = .{ .type = t, .descriptorCount = n };
    const info: vc.VkDescriptorPoolCreateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO,
        .flags = vc.VK_DESCRIPTOR_POOL_CREATE_FREE_DESCRIPTOR_SET_BIT,
        .maxSets = g.sets,
        .poolSizeCount = sizes.len,
        .pPoolSizes = &sizes,
    };
    var handle: vc.VkDescriptorPool = null;
    try vk.call(dev.fns.vkCreateDescriptorPool, .{ dev.handle, &info, null, &handle });
    pools.list.appendAssumeCapacity(.{ .handle = handle, .sets = g.sets, .left = g.counts });
    return pools.list.items.len - 1;
}

/// A descriptor set of `l`, from a pool with room (a new one if need be). A pool with `FREE_DESCRIPTOR_SET` may refuse a set its
/// counts have room for (`FRAGMENTED_POOL`); it is then passed over until a set comes back to it, and a new pool is asked.
fn allocateSet(dev: *Device, l: *const layout.BindGroupLayout) hal.Error!BindGroup {
    const need = l.counts();
    while (true) {
        const found = dev.pools.find(need);
        const index = found orelse try addPool(dev, need);
        const info: vc.VkDescriptorSetAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = dev.pools.list.items[index].handle,
            .descriptorSetCount = 1,
            .pSetLayouts = &l.hal.?.vulkan.handle,
        };
        var set: vc.VkDescriptorSet = null;
        vk.call(dev.fns.vkAllocateDescriptorSets, .{ dev.handle, &info, &set }) catch |e| {
            // A new pool that refuses its first set will refuse it again: that is a failure, not a pool to pass over.
            if (e != error.PoolFull or found == null) return e;
            dev.pools.list.items[index].refused = true;
            continue;
        };
        dev.pools.take(index, need);
        return .{ .set = set, .pool = index };
    }
}

/// The arrays the descriptor writes of one group are made in, allocated before the device mutex is taken.
pub const Scratch = struct {
    buffers: []vc.VkDescriptorBufferInfo,
    images: []vc.VkDescriptorImageInfo,
    writes: []vc.VkWriteDescriptorSet,
};

/// Room for the writes of `count` descriptors (a binding array's elements each).
pub fn scratch(dev: *Device, count: usize) Allocator.Error!Scratch {
    const buffers = try dev.gpa.alloc(vc.VkDescriptorBufferInfo, count);
    errdefer dev.gpa.free(buffers);
    const images = try dev.gpa.alloc(vc.VkDescriptorImageInfo, count);
    errdefer dev.gpa.free(images);
    const writes = try dev.gpa.alloc(vc.VkWriteDescriptorSet, count);
    return .{ .buffers = buffers, .images = images, .writes = writes };
}

/// Frees what `scratch` allocated.
pub fn freeScratch(dev: *Device, s: Scratch) void {
    dev.gpa.free(s.writes);
    dev.gpa.free(s.images);
    dev.gpa.free(s.buffers);
}

/// A set of `l` with the descriptors of `list` (`hal.Device.createBindGroup`) written into it, using `s` (made for every descriptor
/// of `l`). An element of a binding array that `list` leaves out is written too: a null view (`nullDescriptor`), which reads zero,
/// or the device's `nullSampler`.
pub fn createBindGroup(dev: *Device, s: *const Scratch, l: *const layout.BindGroupLayout, list: []const bind_group.Bound) hal.Error!BindGroup {
    var unbound_sampler: vc.VkSampler = null;
    for (l.entries) |le| {
        if (le.kind == .sampler and le.count > 1) unbound_sampler = try dev.nullSampler();
    }
    const a = try allocateSet(dev, l);
    var n: usize = 0;
    var next: usize = 0;
    for (l.entries) |le| for (0..le.count) |k| {
        const w = &s.writes[n];
        const buffer_info = &s.buffers[n];
        const image_info = &s.images[n];
        n += 1;
        w.* = .{
            .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            .dstSet = a.set,
            .dstBinding = le.binding,
            .dstArrayElement = @intCast(k),
            .descriptorCount = 1,
            .descriptorType = vk_layout.descriptorType(le.kind),
            .pImageInfo = image_info,
        };
        const given = next < list.len and list[next].binding == le.binding and list[next].element == k;
        if (!given) {
            // An unbound element of a binding array, which holds only textures and samplers.
            image_info.* = .{ .sampler = if (le.kind == .sampler) unbound_sampler else null, .imageView = null, .imageLayout = vc.VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL };
            continue;
        }
        const b = list[next];
        next += 1;
        switch (b.res) {
            .buffer => |x| {
                buffer_info.* = .{ .buffer = x.buffer.hal.?.vulkan.buffer, .offset = x.offset, .range = x.size };
                w.pBufferInfo = buffer_info;
            },
            .texture => |x| {
                // A storage image is always in `GENERAL`; a sampled one in the layout its texture samples in.
                const image_layout: vc.VkImageLayout = if (x.storage) vc.VK_IMAGE_LAYOUT_GENERAL else vk_texture.sampledLayout(x.view.texture.info.usage);
                image_info.* = .{ .sampler = null, .imageView = x.view.hal.?.vulkan.handle, .imageLayout = image_layout };
                w.pImageInfo = image_info;
            },
            .sampler => |x| {
                image_info.* = .{ .sampler = x.hal.?.vulkan.handle, .imageView = null, .imageLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED };
                w.pImageInfo = image_info;
            },
        }
        if (b.res == .buffer) w.pImageInfo = null;
    };
    dev.fns.vkUpdateDescriptorSets.?(dev.handle, @intCast(n), s.writes.ptr, 0, null);
    return a;
}

/// Returns a group's set (of `need` descriptors) to its pool; nothing uses it any more.
pub fn destroyBindGroup(dev: *Device, g: BindGroup, need: Counts) void {
    _ = dev.fns.vkFreeDescriptorSets.?(dev.handle, dev.pools.list.items[g.pool].handle, 1, &g.set);
    dev.pools.give(g.pool, need);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

test "a pool fits a set while it has sets and descriptors of every type" {
    var p: Pool = .{ .handle = null, .sets = 2, .left = .{ 4, 4, 4, 4, 4 } };
    try testing.expect(p.fits(.{ 4, 0, 0, 0, 0 }));
    try testing.expect(!p.fits(.{ 5, 0, 0, 0, 0 }));
    try testing.expect(!p.fits(.{ 0, 0, 0, 0, 5 }));
    p.sets = 0;
    try testing.expect(!p.fits(.{ 0, 0, 0, 0, 0 }));
}

test "pools double in size up to 1024 sets and always have room for the first set" {
    try testing.expectEqual(@as(u32, 32), geometry(0, @splat(0)).sets);
    try testing.expectEqual(@as(u32, 64), geometry(1, @splat(0)).sets);
    try testing.expectEqual(@as(u32, 1024), geometry(5, @splat(0)).sets);
    try testing.expectEqual(@as(u32, 1024), geometry(40, @splat(0)).sets);
    try testing.expectEqual(Counts{ 128, 128, 128, 128, 128 }, geometry(0, @splat(0)).counts);
    try testing.expectEqual(Counts{ 128, 300, 128, 128, 128 }, geometry(0, .{ 1, 300, 0, 0, 0 }).counts);
}

test "sets are taken from the newest pool with room and given back" {
    var pools: Pools = .{};
    defer pools.list.deinit(testing.allocator);
    try testing.expect(pools.find(.{ 1, 0, 0, 0, 0 }) == null);
    try pools.list.append(testing.allocator, .{ .handle = null, .sets = 2, .left = .{ 2, 2, 2, 2, 2 } });
    try pools.list.append(testing.allocator, .{ .handle = null, .sets = 1, .left = .{ 1, 1, 1, 1, 1 } });
    try testing.expectEqual(@as(?usize, 1), pools.find(.{ 1, 1, 0, 0, 0 }));
    pools.take(1, .{ 1, 1, 0, 0, 0 });
    try testing.expectEqual(@as(?usize, 0), pools.find(.{ 1, 0, 0, 0, 0 })); // the newest has no set left
    try testing.expectEqual(@as(?usize, 0), pools.find(.{ 2, 2, 2, 2, 2 }));
    try testing.expect(pools.find(.{ 3, 0, 0, 0, 0 }) == null);
    pools.take(0, .{ 2, 0, 0, 0, 0 });
    try testing.expectEqual(@as(?usize, null), pools.find(.{ 1, 0, 0, 0, 0 })); // no uniform buffers left in the first
    pools.give(1, .{ 1, 1, 0, 0, 0 });
    try testing.expectEqual(@as(?usize, 1), pools.find(.{ 1, 1, 0, 0, 0 }));
    try testing.expectEqual(@as(u32, 1), pools.list.items[1].sets);
}
