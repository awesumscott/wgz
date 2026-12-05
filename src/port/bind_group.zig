//! Bind groups and the descriptor pools their sets come from (`docs/design/vulkan-backend.md`, "Source layout").
//!
//! A bind group is one `VkDescriptorSet` written when the group is made. Sets come from pools created with
//! `FREE_DESCRIPTOR_SET`, which the device keeps in `Pools`: the accounting is the port's own (a set takes one of the pool's sets
//! and its descriptors of each type), so a set is only asked of a pool with room, and a pool is added when none has. A set goes
//! back when its group is destroyed, which is when nothing can still use it: command buffers and submissions hold references on
//! the groups they record. Empty pools stay until the device is destroyed.
//!
//! This slice binds buffers; texture views and samplers arrive with slice c4.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const state = @import("state.zig");
const layout_mod = @import("layout.zig");
const buffer_mod = @import("buffer.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const BindGroupLayout = layout_mod.BindGroupLayout;
const Counts = layout_mod.Counts;

/// `WGPU_WHOLE_SIZE`: a buffer binding of this size runs to the end of the buffer.
const whole_size = std.math.maxInt(u64);

// ---------------------------------------------------------------- pools

/// One descriptor pool and what is left in it.
pub const Pool = struct {
    handle: vc.VkDescriptorPool,
    sets: u32,
    left: Counts,

    /// Whether one more set of `need` descriptors fits.
    pub fn fits(self: *const Pool, need: Counts) bool {
        if (self.sets == 0) return false;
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

/// The device's descriptor pools. Guarded by the device mutex.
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
        for (&p.left, need) |*have, n| have.* += n;
    }

    /// Destroys every pool, and with them the sets still in them.
    pub fn deinit(self: *Pools, dev: *Device) void {
        for (self.list.items) |p| dev.fns.vkDestroyDescriptorPool.?(dev.handle, p.handle, null);
        self.list.deinit(dev.gpa());
    }
};

/// A set and the pool it came from.
pub const Allocated = struct { set: vc.VkDescriptorSet, pool: usize };

/// Adds a pool that has room for a set of `need`. Caller holds the device mutex.
fn addPoolLocked(dev: *Device, need: Counts) vk.Error!usize {
    const pools = &dev.pools;
    pools.list.ensureUnusedCapacity(dev.gpa(), 1) catch return error.OutOfHostMemory;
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

/// A descriptor set of `l`, from a pool with room (a new one if need be). Caller holds the device mutex.
pub fn allocateSetLocked(dev: *Device, l: *const BindGroupLayout) vk.Error!Allocated {
    const need = l.counts();
    const index = dev.pools.find(need) orelse try addPoolLocked(dev, need);
    const info: vc.VkDescriptorSetAllocateInfo = .{
        .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
        .descriptorPool = dev.pools.list.items[index].handle,
        .descriptorSetCount = 1,
        .pSetLayouts = &l.handle,
    };
    var set: vc.VkDescriptorSet = null;
    try vk.call(dev.fns.vkAllocateDescriptorSets, .{ dev.handle, &info, &set });
    dev.pools.take(index, need);
    return .{ .set = set, .pool = index };
}

/// Returns a set to its pool. Caller holds the device mutex, and nothing uses the set any more.
pub fn freeSetLocked(dev: *Device, a: Allocated, need: Counts) void {
    _ = dev.fns.vkFreeDescriptorSets.?(dev.handle, dev.pools.list.items[a.pool].handle, 1, &a.set);
    dev.pools.give(a.pool, need);
}

// ---------------------------------------------------------------- bind groups

/// One buffer a group binds.
pub const Bound = struct {
    binding: u32,
    /// A reference is held.
    buffer: *Buffer,
    offset: u64,
    /// The size the descriptor covers (a whole-size binding is resolved).
    size: u64,
    /// How a draw's vertex stage, its fragment stage and a compute dispatch use it; null when the layout entry is not visible to
    /// that stage.
    vertex: ?state.Usage,
    fragment: ?state.Usage,
    compute: ?state.Usage,

    /// Whether a draw (`.render`) or a dispatch (`.compute`) uses the binding at all.
    pub fn usedIn(self: Bound, mode: ScopeMode) bool {
        return switch (mode) {
            .render => self.vertex != null or self.fragment != null,
            .compute => self.compute != null,
        };
    }

    /// Whether a draw or a dispatch writes the buffer through the binding.
    pub fn writesIn(self: Bound, mode: ScopeMode) bool {
        return switch (mode) {
            .render => if (self.fragment) |u| u.writes() else false,
            .compute => if (self.compute) |u| u.writes() else false,
        };
    }
};

/// What one usage scope covers: the groups a draw binds or the groups a dispatch binds.
pub const ScopeMode = enum { render, compute };

/// A bind group.
pub const BindGroup = struct {
    object: object.Object,
    device: *Device,
    /// A reference is held (null for an invalid group).
    layout: ?*BindGroupLayout = null,
    bound: []const Bound = &.{},
    set: vc.VkDescriptorSet = null,
    pool: usize = 0,

    pub const kind: object.Kind = .bind_group;

    /// A group for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUBindGroupDescriptor) Allocator.Error!*BindGroup {
        const self = try dev.gpa().create(BindGroup);
        self.* = .{ .object = .init(.bind_group), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, "wgpuDeviceCreateBindGroup", "out of memory", .{});
        };
        return self;
    }

    fn fail(self: *BindGroup, comptime fmt: []const u8, args: anytype) error{Invalid} {
        self.device.fail(.validation, "wgpuDeviceCreateBindGroup", fmt, args);
        return error.Invalid;
    }

    fn build(self: *BindGroup, desc: *const c.WGPUBindGroupDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const l = object.cast(BindGroupLayout, desc.layout, "wgpuDeviceCreateBindGroup");
        if (l.device != dev) return self.fail("the bind group layout belongs to another device", .{});
        if (l.stateProblem()) |m| return self.fail("{s}", .{m});
        const gpa = dev.gpa();
        const entries = l.entries;
        const given = desc.entries[0..desc.entryCount];
        if (given.len != entries.len) return self.fail("the layout has {d} bindings and {d} entries were given", .{ entries.len, given.len });

        // Every layout entry is given once, in whatever order.
        const list = try gpa.alloc(Bound, entries.len);
        defer gpa.free(list);
        const seen = try gpa.alloc(bool, entries.len);
        defer gpa.free(seen);
        @memset(seen, false);
        for (given, 0..) |*e, i| {
            const at = indexOfBinding(entries, e.binding) orelse return self.fail("entry {d} names binding {d}, which the layout does not have", .{ i, e.binding });
            if (seen[at]) return self.fail("binding {d} is given twice", .{e.binding});
            seen[at] = true;
            list[at] = try self.boundOf(e, entries[at]);
        }

        try self.write(l, list);
    }

    /// The buffer binding of entry `e` for layout entry `le`.
    fn boundOf(self: *BindGroup, e: *const c.WGPUBindGroupEntry, le: layout_mod.Entry) error{Invalid}!Bound {
        const dev = self.device;
        const resources = @as(u32, @intFromBool(e.buffer != null)) + @intFromBool(e.sampler != null) + @intFromBool(e.textureView != null);
        if (resources != 1) return self.fail("binding {d} must have exactly one of buffer, sampler and textureView set, not {d}", .{ e.binding, resources });
        const buffer_kind = switch (le.kind) {
            .buffer => |b| b.kind,
            .sampler => return self.fail("binding {d} is a sampler, and samplers arrive with slice c4 of the port", .{e.binding}),
            .texture, .storage_texture => return self.fail("binding {d} is a texture, and texture bindings arrive with slice c4 of the port", .{e.binding}),
        };
        if (e.buffer == null) return self.fail("binding {d} is a buffer binding but no buffer was given", .{e.binding});
        const buf = object.cast(Buffer, e.buffer, "wgpuDeviceCreateBindGroup");
        if (buf.device != dev) return self.fail("the buffer of binding {d} belongs to another device", .{e.binding});
        if (buf.stateProblem()) |m| return self.fail("binding {d}: {s}", .{ e.binding, m });
        // The range must lie inside the buffer, whatever the build checks: it is what the descriptor says the GPU may touch.
        if (e.offset > buf.size) return self.fail("binding {d}: the offset {d} is past the buffer's {d} bytes", .{ e.binding, e.offset, buf.size });
        const size = if (e.size == whole_size) buf.size - e.offset else e.size;
        if (size > buf.size - e.offset) return self.fail("binding {d}: the range of {d} bytes at offset {d} runs past the buffer's {d} bytes", .{ e.binding, size, e.offset, buf.size });
        if (size == 0) return self.fail("binding {d}: the range is empty", .{e.binding});
        if (errors.validation) {
            const uniform = buffer_kind == .uniform;
            const wanted: u64 = if (uniform) c.WGPUBufferUsage_Uniform else c.WGPUBufferUsage_Storage;
            const align_to: u64 = if (uniform) dev.limits.minUniformBufferOffsetAlignment else dev.limits.minStorageBufferOffsetAlignment;
            const max: u64 = if (uniform) dev.limits.maxUniformBufferBindingSize else dev.limits.maxStorageBufferBindingSize;
            if (buf.usage & wanted == 0) return self.fail("binding {d}: the buffer lacks the {s} usage", .{ e.binding, if (buffer_kind == .uniform) "UNIFORM" else "STORAGE" });
            if (e.offset % align_to != 0) return self.fail("binding {d}: the offset {d} is not a multiple of {d}", .{ e.binding, e.offset, align_to });
            if (size > max) return self.fail("binding {d}: the range of {d} bytes is above the binding size limit {d}", .{ e.binding, size, max });
            if (size < le.kind.buffer.min_size) return self.fail("binding {d}: the range of {d} bytes is below the layout's minimum binding size {d}", .{ e.binding, size, le.kind.buffer.min_size });
        }
        const vis = le.visibility;
        // A storage buffer the vertex stage sees is read only (the layout rule that forbids otherwise is a validation one).
        const vertex_usage: state.Usage = if (buffer_kind == .uniform) .uniform_vertex else .storage_read_vertex;
        const fragment_usage: state.Usage = switch (buffer_kind) {
            .uniform => .uniform_fragment,
            .storage => .storage_write_fragment,
            .read_only_storage => .storage_read_fragment,
        };
        const compute_usage: state.Usage = switch (buffer_kind) {
            .uniform => .uniform_compute,
            .storage => .storage_write_compute,
            .read_only_storage => .storage_read_compute,
        };
        return .{
            .binding = e.binding,
            .buffer = buf,
            .offset = e.offset,
            .size = size,
            .vertex = if (vis & c.WGPUShaderStage_Vertex != 0) vertex_usage else null,
            .fragment = if (vis & c.WGPUShaderStage_Fragment != 0) fragment_usage else null,
            .compute = if (vis & c.WGPUShaderStage_Compute != 0) compute_usage else null,
        };
    }

    /// Allocates the set, writes the descriptors and takes the references. `list` is copied.
    pub fn write(self: *BindGroup, l: *BindGroupLayout, list: []const Bound) !void {
        const dev = self.device;
        const gpa = dev.gpa();
        const own = try gpa.dupe(Bound, list);
        errdefer gpa.free(own);
        const infos = try gpa.alloc(vc.VkDescriptorBufferInfo, list.len);
        defer gpa.free(infos);
        const writes = try gpa.alloc(vc.VkWriteDescriptorSet, list.len);
        defer gpa.free(writes);

        dev.mutex.lock();
        var gone: ?Bound = null;
        var allocated: vk.Error!Allocated = undefined;
        // A buffer destroyed since the checks above has no Vulkan buffer any more.
        for (list) |b| if (b.buffer.stateProblem() != null) {
            gone = b;
            break;
        };
        if (gone == null) {
            allocated = allocateSetLocked(dev, l);
            if (allocated) |a| {
                for (list, infos, writes, l.entries) |b, *info, *w, le| {
                    info.* = .{ .buffer = b.buffer.vk_buffer, .offset = b.offset, .range = b.size };
                    w.* = .{
                        .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                        .dstSet = a.set,
                        .dstBinding = b.binding,
                        .descriptorCount = 1,
                        .descriptorType = le.kind.descriptorType(),
                        .pBufferInfo = info,
                    };
                }
                dev.fns.vkUpdateDescriptorSets.?(dev.handle, @intCast(writes.len), writes.ptr, 0, null);
            } else |_| {}
        }
        dev.mutex.unlock();
        if (gone) |b| return self.fail("binding {d}: {s}", .{ b.binding, b.buffer.stateProblem().? });
        const a = allocated catch |e| {
            dev.failCreation("wgpuDeviceCreateBindGroup", "bind group", e);
            return e;
        };
        for (list) |b| object.retain(b.buffer);
        object.retain(l);
        self.layout = l;
        self.bound = own;
        self.set = a.set;
        self.pool = a.pool;
    }

    /// Frees the group: its set goes back to its pool and its references are dropped.
    pub fn destroy(self: *BindGroup) void {
        const dev = self.device;
        if (self.layout) |l| {
            dev.mutex.lock();
            freeSetLocked(dev, .{ .set = self.set, .pool = self.pool }, l.counts());
            dev.mutex.unlock();
            for (self.bound) |b| object.release(b.buffer);
            object.release(l);
        }
        dev.gpa().free(self.bound);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Why a call cannot use this group because of its state, or null.
    pub fn stateProblem(self: *const BindGroup) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the bind group is invalid";
    }

    /// Why a submission cannot use this group, or null: a buffer it binds was destroyed, or is mapped.
    pub fn useProblem(self: *const BindGroup) ?events.Message {
        for (self.bound) |b| {
            if (b.buffer.stateProblem()) |m| return .print("a bind group binds a buffer, but {s}", .{m});
            if (b.buffer.map != .unmapped) return .init("a bind group binds a buffer that is mapped or has a map pending");
        }
        return null;
    }
};

/// The index of `binding` in `entries` (sorted by binding), or null.
fn indexOfBinding(entries: []const layout_mod.Entry, binding: u32) ?usize {
    const e = layout_mod.find(entries, binding) orelse return null;
    return (@intFromPtr(e) - @intFromPtr(entries.ptr)) / @sizeOf(layout_mod.Entry);
}

/// Why the groups bound for one compute dispatch or one draw cannot all be used at once, or null: a buffer it writes may be bound
/// only once in it (WebGPU's usage scope, which is per resource, not per range). A render pass's scope is the whole pass in the
/// WebGPU spec; this checks each draw's groups only.
pub fn scopeConflict(groups: []const *const BindGroup, mode: ScopeMode) ?events.Message {
    for (groups, 0..) |g, gi| for (g.bound) |w| {
        if (!w.writesIn(mode)) continue;
        for (groups, 0..) |other, oi| for (other.bound) |b| {
            if (!b.usedIn(mode) or b.buffer != w.buffer) continue;
            if (gi == oi and b.binding == w.binding) continue;
            return .print("binding {d} of group {d} writes a buffer that binding {d} of group {d} also binds in the same dispatch", .{ w.binding, gi, b.binding, oi });
        };
    };
    return null;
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
