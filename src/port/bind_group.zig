//! Bind groups and the descriptor pools their sets come from (`docs/design/vulkan-backend.md`, "Source layout").
//!
//! A bind group is one `VkDescriptorSet` written when the group is made. Sets come from pools created with
//! `FREE_DESCRIPTOR_SET`, which the device keeps in `Pools`: the accounting is the port's own (a set takes one of the pool's sets
//! and its descriptors of each type), so a set is only asked of a pool with room, and a pool is added when none has. A set goes
//! back when its group is destroyed, which is when nothing can still use it: command buffers and submissions hold references on
//! the groups they record. Empty pools stay until the device is destroyed.
//!
//! A group binds buffers, samplers and texture views (sampled and storage). Its descriptors are written when it is made, so a
//! sampled view's layout is the one its texture samples in (`vulkan/texture.zig`, `sampledLayout`) and a storage view's is `GENERAL`.
const std = @import("std");
const c = @import("c");
const vk = @import("vk.zig");
const vk_texture = @import("vulkan/texture.zig");
const object = @import("object.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const state = @import("state.zig");
const layout_mod = @import("layout.zig");
const buffer_mod = @import("buffer.zig");
const texture_mod = @import("texture.zig");
const sampler_mod = @import("sampler.zig");
const format = @import("format.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const vc = vk.c;
const Device = device_mod.Device;
const Buffer = buffer_mod.Buffer;
const Texture = texture_mod.Texture;
const TextureView = texture_mod.TextureView;
const Sampler = sampler_mod.Sampler;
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
        p.refused = false;
        for (&p.left, need) |*have, n| have.* += n;
    }

    /// Destroys every pool, and with them the sets still in them.
    pub fn deinit(self: *Pools, dev: *Device) void {
        for (self.list.items) |p| dev.hal.vulkan.fns.vkDestroyDescriptorPool.?(dev.hal.vulkan.handle, p.handle, null);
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
    try vk.call(dev.hal.vulkan.fns.vkCreateDescriptorPool, .{ dev.hal.vulkan.handle, &info, null, &handle });
    pools.list.appendAssumeCapacity(.{ .handle = handle, .sets = g.sets, .left = g.counts });
    return pools.list.items.len - 1;
}

/// A descriptor set of `l`, from a pool with room (a new one if need be). A pool with `FREE_DESCRIPTOR_SET` may refuse a set its
/// counts have room for (`FRAGMENTED_POOL`); it is then passed over until a set comes back to it, and a new pool is asked. Caller
/// holds the device mutex.
pub fn allocateSetLocked(dev: *Device, l: *const BindGroupLayout) vk.Error!Allocated {
    const need = l.counts();
    while (true) {
        const found = dev.pools.find(need);
        const index = found orelse try addPoolLocked(dev, need);
        const info: vc.VkDescriptorSetAllocateInfo = .{
            .sType = vc.VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO,
            .descriptorPool = dev.pools.list.items[index].handle,
            .descriptorSetCount = 1,
            .pSetLayouts = &l.handle,
        };
        var set: vc.VkDescriptorSet = null;
        vk.call(dev.hal.vulkan.fns.vkAllocateDescriptorSets, .{ dev.hal.vulkan.handle, &info, &set }) catch |e| {
            // A new pool that refuses its first set will refuse it again: that is a failure, not a pool to pass over.
            if (e != error.PoolFull or found == null) return e;
            dev.pools.list.items[index].refused = true;
            continue;
        };
        dev.pools.take(index, need);
        return .{ .set = set, .pool = index };
    }
}

/// Returns a set to its pool. Caller holds the device mutex, and nothing uses the set any more.
pub fn freeSetLocked(dev: *Device, a: Allocated, need: Counts) void {
    _ = dev.hal.vulkan.fns.vkFreeDescriptorSets.?(dev.hal.vulkan.handle, dev.pools.list.items[a.pool].handle, 1, &a.set);
    dev.pools.give(a.pool, need);
}

// ---------------------------------------------------------------- bind groups

/// A buffer binding of a group.
pub const BufferBinding = struct {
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
    pub fn usedIn(self: BufferBinding, mode: ScopeMode) bool {
        return switch (mode) {
            .render => self.vertex != null or self.fragment != null,
            .compute => self.compute != null,
        };
    }

    /// Whether a draw or a dispatch writes the buffer through the binding.
    pub fn writesIn(self: BufferBinding, mode: ScopeMode) bool {
        return switch (mode) {
            .render => if (self.fragment) |u| u.writes() else false,
            .compute => if (self.compute) |u| u.writes() else false,
        };
    }
};

/// A texture view binding of a group, sampled or storage.
pub const TextureBinding = struct {
    /// A reference is held.
    view: *TextureView,
    /// Whether the layout entry is a storage texture.
    storage: bool,
    /// How a draw's vertex stage, its fragment stage and a compute dispatch use the view; null when the layout entry is not visible
    /// to that stage.
    vertex: ?state.TextureUsage,
    fragment: ?state.TextureUsage,
    compute: ?state.TextureUsage,

    /// The use a draw (`.render`, both stages together) or a dispatch (`.compute`) makes of the view, one usage per stage that sees it.
    pub fn usages(self: TextureBinding, mode: ScopeMode) state.TextureUsages {
        var set: state.TextureUsages = .empty;
        switch (mode) {
            .render => {
                if (self.vertex) |u| set.insert(u);
                if (self.fragment) |u| set.insert(u);
            },
            .compute => if (self.compute) |u| set.insert(u),
        }
        return set;
    }

    /// Whether a draw or a dispatch writes the view through the binding.
    pub fn writesIn(self: TextureBinding, mode: ScopeMode) bool {
        var it = self.usages(mode).iterator();
        while (it.next()) |u| if (u.writes()) return true;
        return false;
    }

    /// The subresources the view covers.
    pub fn range(self: TextureBinding) Texture.SubRange {
        const v = self.view.info;
        return .{ .mip = v.base_mip, .mips = v.mip_count, .layer = v.base_layer, .layers = v.layer_count, .aspect = v.aspect };
    }
};

/// What one binding of a group holds.
pub const Resource = union(enum) {
    buffer: BufferBinding,
    texture: TextureBinding,
    /// A reference is held.
    sampler: *Sampler,
};

/// One binding of a group.
pub const Bound = struct {
    binding: u32,
    res: Resource,
};

/// What a group's bindings reference, one reference each; released with the group or when one is not made.
fn releaseResource(r: Resource) void {
    switch (r) {
        .buffer => |b| object.release(b.buffer),
        .texture => |t| object.release(t.view),
        .sampler => |s| object.release(s),
    }
}

/// The most distinct textures one pass or one dispatch may bind: the port gathers their barriers in fixed room, and refuses more.
pub const max_bound_textures = 256;

/// What one usage scope covers: the groups a draw binds or the groups a dispatch binds.
pub const ScopeMode = enum { render, compute };

/// What a texture view offers the binding it is put in, for `textureProblem` and `storageProblem`.
pub const ViewFacts = struct {
    /// The sample type of the view's format and aspect (`viewSampleType`).
    sample_type: c.WGPUTextureSampleType,
    dimension: c.WGPUTextureViewDimension,
    multisampled: bool,
    /// The view's usage.
    usage: u64,
    format: c.WGPUTextureFormat,
    mip_count: u32,
};

/// The sample type a view of `aspect` of format `s` has: the depth aspect is `depth`, the stencil aspect `uint`, a float32 format
/// `float` with the float32-filterable feature and `unfilterable-float` without it.
pub fn viewSampleType(s: *const format.Spec, aspect: format.Aspect, float32_filterable: bool) c.WGPUTextureSampleType {
    return switch (s.sample) {
        .float => c.WGPUTextureSampleType_Float,
        .unfilterable_float => if (float32_filterable) c.WGPUTextureSampleType_Float else c.WGPUTextureSampleType_UnfilterableFloat,
        .depth => if (aspect == .stencil) c.WGPUTextureSampleType_Uint else c.WGPUTextureSampleType_Depth, // every depth-stencil format
        .sint => c.WGPUTextureSampleType_Sint,
        .uint => c.WGPUTextureSampleType_Uint,
    };
}

fn sampleTypeName(t: c.WGPUTextureSampleType) []const u8 {
    return switch (t) {
        c.WGPUTextureSampleType_Float => "float",
        c.WGPUTextureSampleType_UnfilterableFloat => "unfilterable-float",
        c.WGPUTextureSampleType_Depth => "depth",
        c.WGPUTextureSampleType_Sint => "sint",
        c.WGPUTextureSampleType_Uint => "uint",
        else => "unknown",
    };
}

fn dimensionName(d: c.WGPUTextureViewDimension) []const u8 {
    return switch (d) {
        c.WGPUTextureViewDimension_1D => "1d",
        c.WGPUTextureViewDimension_2D => "2d",
        c.WGPUTextureViewDimension_2DArray => "2d-array",
        c.WGPUTextureViewDimension_Cube => "cube",
        c.WGPUTextureViewDimension_CubeArray => "cube-array",
        c.WGPUTextureViewDimension_3D => "3d",
        else => "unknown",
    };
}

/// Whether a layout entry of sample type `want` takes a view of `have`: `float` only a filterable one, `unfilterable-float` any
/// float and also depth (WebGPU's format table lists both for a depth aspect), the others only their own.
pub fn sampleTypeFits(want: c.WGPUTextureSampleType, have: c.WGPUTextureSampleType) bool {
    return switch (want) {
        c.WGPUTextureSampleType_UnfilterableFloat => have == c.WGPUTextureSampleType_Float or have == c.WGPUTextureSampleType_UnfilterableFloat or have == c.WGPUTextureSampleType_Depth,
        else => want == have,
    };
}

/// Why a view cannot be bound to the sampled texture entry `want`, or null: the dimension, multisampling and sample type must
/// agree, and the view must be usable as a texture binding.
pub fn textureProblem(want: @FieldType(layout_mod.Binding, "texture"), have: ViewFacts) ?events.Message {
    if (have.usage & c.WGPUTextureUsage_TextureBinding == 0) return .init("the view's usage lacks TEXTURE_BINDING");
    if (have.dimension != want.dimension) return .print("the layout wants a {s} view and the view is {s}", .{ dimensionName(want.dimension), dimensionName(have.dimension) });
    if (have.multisampled != want.multisampled) return .print("the layout is {s} and the view's texture is {s}", .{ if (want.multisampled) "multisampled" else "single-sampled", if (have.multisampled) "multisampled" else "single-sampled" });
    if (!sampleTypeFits(want.sample_type, have.sample_type)) return .print("the layout wants sample type {s} and the view's is {s}", .{ sampleTypeName(want.sample_type), sampleTypeName(have.sample_type) });
    return null;
}

/// Why a view cannot be bound to the storage texture entry `want`, or null: the dimension and format must agree, the view has one
/// mip level, and it is usable as a storage binding.
pub fn storageProblem(want: @FieldType(layout_mod.Binding, "storage_texture"), have: ViewFacts) ?events.Message {
    if (have.usage & c.WGPUTextureUsage_StorageBinding == 0) return .init("the view's usage lacks STORAGE_BINDING");
    if (have.dimension != want.dimension) return .print("the layout wants a {s} view and the view is {s}", .{ dimensionName(want.dimension), dimensionName(have.dimension) });
    if (have.format != want.format) return .print("the layout's storage format is {d} and the view's is {d}", .{ want.format, have.format });
    if (have.mip_count != 1) return .print("a storage view has one mip level, not {d}", .{have.mip_count});
    return null;
}

/// Why a sampler cannot be bound to a layout entry of `kind`, or null: a comparison entry takes a comparing sampler and the others a
/// plain one, and a non-filtering entry takes only nearest filters.
pub fn samplerProblem(kind: layout_mod.SamplerKind, comparison: bool, filtering: bool) ?events.Message {
    if ((kind == .comparison) != comparison) return .print("the layout's sampler is {s} and the sampler {s}", .{ if (kind == .comparison) "a comparison one" else "not a comparison one", if (comparison) "compares" else "does not compare" });
    if (kind == .non_filtering and filtering) return .init("the layout's sampler is non-filtering and the sampler has a linear filter");
    return null;
}

/// The usage of a texture binding for each stage that sees it.
fn textureUsagesOf(le: layout_mod.Entry) struct { vertex: ?state.TextureUsage, fragment: ?state.TextureUsage, compute: ?state.TextureUsage } {
    const vis = le.visibility;
    const v = vis & c.WGPUShaderStage_Vertex != 0;
    const f = vis & c.WGPUShaderStage_Fragment != 0;
    const k = vis & c.WGPUShaderStage_Compute != 0;
    if (le.kind == .texture) return .{
        .vertex = if (v) .sampled_vertex else null,
        .fragment = if (f) .sampled_fragment else null,
        .compute = if (k) .sampled_compute else null,
    };
    const writes = le.kind.storage_texture.access != c.WGPUStorageTextureAccess_ReadOnly; // the caller passes a texture entry
    return .{
        .vertex = if (v) .storage_read_vertex else null,
        .fragment = if (f) (if (writes) state.TextureUsage.storage_write_fragment else .storage_read_fragment) else null,
        .compute = if (k) (if (writes) state.TextureUsage.storage_write_compute else .storage_read_compute) else null,
    };
}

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

        // Every layout entry is given once, in whatever order. The references of the bindings made so far are taken at the end, so a
        // failure in between has none to give back.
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

    /// The binding of entry `e` for layout entry `le`.
    fn boundOf(self: *BindGroup, e: *const c.WGPUBindGroupEntry, le: layout_mod.Entry) error{Invalid}!Bound {
        const resources = @as(u32, @intFromBool(e.buffer != null)) + @intFromBool(e.sampler != null) + @intFromBool(e.textureView != null);
        if (resources != 1) return self.fail("binding {d} must have exactly one of buffer, sampler and textureView set, not {d}", .{ e.binding, resources });
        return switch (le.kind) {
            .buffer => |b| .{ .binding = e.binding, .res = .{ .buffer = try self.bufferOf(e, le, b.kind) } },
            .sampler => |k| .{ .binding = e.binding, .res = .{ .sampler = try self.samplerOf(e, k) } },
            .texture, .storage_texture => .{ .binding = e.binding, .res = .{ .texture = try self.textureOf(e, le) } },
        };
    }

    /// The sampler binding of `e`, whose layout entry is of `kind`.
    fn samplerOf(self: *BindGroup, e: *const c.WGPUBindGroupEntry, kind_: layout_mod.SamplerKind) error{Invalid}!*Sampler {
        const dev = self.device;
        if (e.sampler == null) return self.fail("binding {d} is a sampler binding but no sampler was given", .{e.binding});
        const s = object.cast(Sampler, e.sampler, "wgpuDeviceCreateBindGroup");
        if (s.device != dev) return self.fail("the sampler of binding {d} belongs to another device", .{e.binding});
        if (s.stateProblem()) |m| return self.fail("binding {d}: {s}", .{ e.binding, m });
        if (errors.validation) if (samplerProblem(kind_, s.comparison, s.filtering)) |m| return self.fail("binding {d}: {s}", .{ e.binding, m.text() });
        return s;
    }

    /// The texture binding of `e`, whose layout entry `le` is a sampled or a storage texture.
    fn textureOf(self: *BindGroup, e: *const c.WGPUBindGroupEntry, le: layout_mod.Entry) error{Invalid}!TextureBinding {
        const dev = self.device;
        if (e.textureView == null) return self.fail("binding {d} is a texture binding but no texture view was given", .{e.binding});
        const view = object.cast(TextureView, e.textureView, "wgpuDeviceCreateBindGroup");
        if (view.texture.device != dev) return self.fail("the texture view of binding {d} belongs to another device", .{e.binding});
        if (view.stateProblem()) |m| return self.fail("binding {d}: {s}", .{ e.binding, m });
        const tex = view.texture;
        const spec = tex.resolved.?.spec;
        const is_storage = le.kind == .storage_texture;
        // What Vulkan needs of the image and the view, whatever the build: the usage bit the descriptor type is, and one aspect of a
        // depth-stencil format (VUID-VkDescriptorImageInfo-imageView-01976).
        const needed: u64 = if (is_storage) c.WGPUTextureUsage_StorageBinding else c.WGPUTextureUsage_TextureBinding;
        if (tex.info.usage & needed == 0) return self.fail("binding {d}: the view's texture lacks the {s} usage", .{ e.binding, if (is_storage) "STORAGE_BINDING" else "TEXTURE_BINDING" });
        if (spec.isDepthStencil() and view.info.aspect == .all) return self.fail("binding {d}: a view of a depth-stencil format needs one aspect to be bound", .{e.binding});
        if (errors.validation) {
            const facts: ViewFacts = .{
                .sample_type = viewSampleType(spec, view.info.aspect, dev.features.contains(.float32_filterable)),
                .dimension = view.info.dimension,
                .multisampled = tex.info.sample_count > 1,
                .usage = view.info.usage,
                .format = view.info.format,
                .mip_count = view.info.mip_count,
            };
            const problem = if (is_storage) storageProblem(le.kind.storage_texture, facts) else textureProblem(le.kind.texture, facts);
            if (problem) |m| return self.fail("binding {d}: {s}", .{ e.binding, m.text() });
        }
        const u = textureUsagesOf(le);
        return .{ .view = view, .storage = is_storage, .vertex = u.vertex, .fragment = u.fragment, .compute = u.compute };
    }

    /// The buffer binding of entry `e` for layout entry `le`, a buffer entry of `buffer_kind`.
    fn bufferOf(self: *BindGroup, e: *const c.WGPUBindGroupEntry, le: layout_mod.Entry, buffer_kind: layout_mod.BufferKind) error{Invalid}!BufferBinding {
        const dev = self.device;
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
            .buffer = buf,
            .offset = e.offset,
            .size = size,
            .vertex = if (vis & c.WGPUShaderStage_Vertex != 0) vertex_usage else null,
            .fragment = if (vis & c.WGPUShaderStage_Fragment != 0) fragment_usage else null,
            .compute = if (vis & c.WGPUShaderStage_Compute != 0) compute_usage else null,
        };
    }

    /// The first reason a binding's resource cannot be used any more (a buffer or texture destroyed since the checks), or null.
    fn goneProblem(b: Bound) ?[]const u8 {
        return switch (b.res) {
            .buffer => |x| x.buffer.stateProblem(),
            .texture => |x| x.view.stateProblem(),
            .sampler => |x| x.stateProblem(),
        };
    }

    /// Allocates the set, writes the descriptors and takes the references. `list` is copied.
    pub fn write(self: *BindGroup, l: *BindGroupLayout, list: []const Bound) !void {
        const dev = self.device;
        const gpa = dev.gpa();
        const own = try gpa.dupe(Bound, list);
        errdefer gpa.free(own);
        const buffers = try gpa.alloc(vc.VkDescriptorBufferInfo, list.len);
        defer gpa.free(buffers);
        const images = try gpa.alloc(vc.VkDescriptorImageInfo, list.len);
        defer gpa.free(images);
        const writes = try gpa.alloc(vc.VkWriteDescriptorSet, list.len);
        defer gpa.free(writes);

        dev.mutex.lock();
        var gone: ?Bound = null;
        var allocated: vk.Error!Allocated = undefined;
        // A resource destroyed since the checks above has no Vulkan object any more.
        for (list) |b| if (goneProblem(b) != null) {
            gone = b;
            break;
        };
        if (gone == null) {
            allocated = allocateSetLocked(dev, l);
            if (allocated) |a| {
                for (list, buffers, images, writes, l.entries) |b, *buffer_info, *image_info, *w, le| {
                    w.* = .{
                        .sType = vc.VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
                        .dstSet = a.set,
                        .dstBinding = b.binding,
                        .descriptorCount = 1,
                        .descriptorType = le.kind.descriptorType(),
                    };
                    switch (b.res) {
                        .buffer => |x| {
                            buffer_info.* = .{ .buffer = if (x.buffer.hal) |h| h.vulkan.buffer else null, .offset = x.offset, .range = x.size };
                            w.pBufferInfo = buffer_info;
                        },
                        .texture => |x| {
                            // A storage image is always in `GENERAL`; a sampled one in the layout its texture samples in.
                            const layout: vc.VkImageLayout = if (x.storage) vc.VK_IMAGE_LAYOUT_GENERAL else vk_texture.sampledLayout(x.view.texture.info.usage);
                            image_info.* = .{ .sampler = null, .imageView = if (x.view.hal) |h| h.vulkan.handle else null, .imageLayout = layout };
                            w.pImageInfo = image_info;
                        },
                        .sampler => |x| {
                            image_info.* = .{ .sampler = if (x.hal) |h| h.vulkan.handle else null, .imageView = null, .imageLayout = vc.VK_IMAGE_LAYOUT_UNDEFINED };
                            w.pImageInfo = image_info;
                        },
                    }
                }
                dev.hal.vulkan.fns.vkUpdateDescriptorSets.?(dev.hal.vulkan.handle, @intCast(writes.len), writes.ptr, 0, null);
            } else |_| {}
        }
        dev.mutex.unlock();
        if (gone) |b| return self.fail("binding {d}: {s}", .{ b.binding, goneProblem(b).? });
        const a = allocated catch |e| {
            dev.failCreation("wgpuDeviceCreateBindGroup", "bind group", e);
            return e;
        };
        for (list) |b| switch (b.res) {
            .buffer => |x| object.retain(x.buffer),
            .texture => |x| object.retain(x.view),
            .sampler => |x| object.retain(x),
        };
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
            for (self.bound) |b| releaseResource(b.res);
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

    /// Why a submission cannot use this group, or null: a buffer it binds was destroyed, or is mapped, or a texture or sampler it
    /// binds was destroyed.
    pub fn useProblem(self: *const BindGroup) ?events.Message {
        for (self.bound) |b| switch (b.res) {
            .buffer => |x| {
                if (x.buffer.stateProblem()) |m| return .print("a bind group binds a buffer, but {s}", .{m});
                if (x.buffer.map != .unmapped) return .init("a bind group binds a buffer that is mapped or has a map pending");
            },
            .texture => |x| if (x.view.stateProblem()) |m| return .print("a bind group binds a texture view, but {s}", .{m}),
            .sampler => |x| if (x.stateProblem()) |m| return .print("a bind group binds a sampler, but {s}", .{m}),
        };
        return null;
    }
};

/// The index of `binding` in `entries` (sorted by binding), or null.
fn indexOfBinding(entries: []const layout_mod.Entry, binding: u32) ?usize {
    const e = layout_mod.find(entries, binding) orelse return null;
    return (@intFromPtr(e) - @intFromPtr(entries.ptr)) / @sizeOf(layout_mod.Entry);
}

/// Whether two view ranges of one texture share a subresource: mips and layers overlap, and so do the aspects (`all` is each).
pub fn rangesOverlap(a: Texture.SubRange, b: Texture.SubRange) bool {
    if (a.mip + a.mips <= b.mip or b.mip + b.mips <= a.mip) return false;
    if (a.layer + a.layers <= b.layer or b.layer + b.layers <= a.layer) return false;
    return a.aspect == .all or b.aspect == .all or a.aspect == b.aspect;
}

/// How many different textures the groups bind (each counted once).
pub fn textureCount(groups: []const *const BindGroup) usize {
    var n: usize = 0;
    for (groups, 0..) |g, gi| for (g.bound, 0..) |b, bi| {
        if (b.res != .texture) continue;
        const tex = b.res.texture.view.texture;
        const earlier = for (groups[0 .. gi + 1], 0..) |og, ogi| {
            const upto = if (ogi == gi) bi else og.bound.len;
            const hit = for (og.bound[0..upto]) |ob| {
                if (ob.res == .texture and ob.res.texture.view.texture == tex) break true;
            } else false;
            if (hit) break true;
        } else false;
        if (!earlier) n += 1;
    };
    return n;
}

/// Why the groups bound for one compute dispatch or one draw cannot all be used at once, or null: a buffer it writes may be bound
/// only once in it (WebGPU's usage scope, which is per resource, not per range), and a texture subresource it writes may not be
/// bound again, whatever the way. A render pass's scope is the whole pass in the WebGPU spec; this checks each draw's groups only.
pub fn scopeConflict(groups: []const *const BindGroup, mode: ScopeMode) ?events.Message {
    for (groups, 0..) |g, gi| for (g.bound) |w| switch (w.res) {
        .buffer => |wb| {
            if (!wb.writesIn(mode)) continue;
            for (groups, 0..) |other, oi| for (other.bound) |b| {
                if (b.res != .buffer) continue;
                if (!b.res.buffer.usedIn(mode) or b.res.buffer.buffer != wb.buffer) continue;
                if (gi == oi and b.binding == w.binding) continue;
                return .print("binding {d} of group {d} writes a buffer that binding {d} of group {d} also binds in the same dispatch", .{ w.binding, gi, b.binding, oi });
            };
        },
        .texture => |wt| {
            if (!wt.writesIn(mode)) continue;
            for (groups, 0..) |other, oi| for (other.bound) |b| {
                if (b.res != .texture) continue;
                const bt = b.res.texture;
                if (bt.usages(mode).count() == 0 or bt.view.texture != wt.view.texture) continue;
                if (gi == oi and b.binding == w.binding) continue;
                if (!rangesOverlap(wt.range(), bt.range())) continue;
                return .print("binding {d} of group {d} writes a texture subresource that binding {d} of group {d} also binds in the same dispatch", .{ w.binding, gi, b.binding, oi });
            };
        },
        .sampler => {},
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

test "a view's sample type follows its format and aspect, and float32 formats are float only with the feature" {
    const spec = format.spec;
    const float: c.WGPUTextureSampleType = c.WGPUTextureSampleType_Float;
    try testing.expectEqual(@as(c.WGPUTextureSampleType, float), viewSampleType(spec(c.WGPUTextureFormat_RGBA8Unorm).?, .all, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, float), viewSampleType(spec(c.WGPUTextureFormat_R8Unorm).?, .all, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_UnfilterableFloat), viewSampleType(spec(c.WGPUTextureFormat_R32Float).?, .all, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, float), viewSampleType(spec(c.WGPUTextureFormat_R32Float).?, .all, true));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, float), viewSampleType(spec(c.WGPUTextureFormat_RGBA32Float).?, .all, true));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Uint), viewSampleType(spec(c.WGPUTextureFormat_R32Uint).?, .all, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Sint), viewSampleType(spec(c.WGPUTextureFormat_R8Sint).?, .all, false));
    const d24s8 = spec(c.WGPUTextureFormat_Depth24PlusStencil8).?;
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Depth), viewSampleType(d24s8, .depth, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Uint), viewSampleType(d24s8, .stencil, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Depth), viewSampleType(spec(c.WGPUTextureFormat_Depth32Float).?, .depth, false));
    try testing.expectEqual(@as(c.WGPUTextureSampleType, c.WGPUTextureSampleType_Uint), viewSampleType(spec(c.WGPUTextureFormat_Stencil8).?, .stencil, false));
}

test "a layout sample type takes the view sample types WebGPU lists for it" {
    const T = c.WGPUTextureSampleType;
    const all = [_]T{ c.WGPUTextureSampleType_Float, c.WGPUTextureSampleType_UnfilterableFloat, c.WGPUTextureSampleType_Depth, c.WGPUTextureSampleType_Sint, c.WGPUTextureSampleType_Uint };
    // want, then the haves it takes
    const table = [_]struct { want: T, takes: []const T }{
        .{ .want = c.WGPUTextureSampleType_Float, .takes = &.{c.WGPUTextureSampleType_Float} },
        .{ .want = c.WGPUTextureSampleType_UnfilterableFloat, .takes = &.{ c.WGPUTextureSampleType_Float, c.WGPUTextureSampleType_UnfilterableFloat, c.WGPUTextureSampleType_Depth } },
        .{ .want = c.WGPUTextureSampleType_Depth, .takes = &.{c.WGPUTextureSampleType_Depth} },
        .{ .want = c.WGPUTextureSampleType_Sint, .takes = &.{c.WGPUTextureSampleType_Sint} },
        .{ .want = c.WGPUTextureSampleType_Uint, .takes = &.{c.WGPUTextureSampleType_Uint} },
    };
    for (table) |row| for (all) |have| {
        const takes = std.mem.indexOfScalar(T, row.takes, have) != null;
        try testing.expectEqual(takes, sampleTypeFits(row.want, have));
    };
}

test "texture, storage and sampler bindings name what does not fit" {
    const view: ViewFacts = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false, .usage = c.WGPUTextureUsage_TextureBinding | c.WGPUTextureUsage_StorageBinding, .format = c.WGPUTextureFormat_R32Float, .mip_count = 1 };
    const sampled: @FieldType(layout_mod.Binding, "texture") = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false };
    try testing.expect(textureProblem(sampled, view) == null);
    var v = view;
    v.usage = c.WGPUTextureUsage_StorageBinding;
    try testing.expectEqualStrings("the view's usage lacks TEXTURE_BINDING", textureProblem(sampled, v).?.text());
    v = view;
    v.dimension = c.WGPUTextureViewDimension_CubeArray;
    try testing.expectEqualStrings("the layout wants a 2d view and the view is cube-array", textureProblem(sampled, v).?.text());
    v = view;
    v.multisampled = true;
    try testing.expectEqualStrings("the layout is single-sampled and the view's texture is multisampled", textureProblem(sampled, v).?.text());
    v = view;
    v.sample_type = c.WGPUTextureSampleType_UnfilterableFloat;
    try testing.expectEqualStrings("the layout wants sample type float and the view's is unfilterable-float", textureProblem(sampled, v).?.text());
    v.sample_type = c.WGPUTextureSampleType_Sint;
    try testing.expectEqualStrings("the layout wants sample type float and the view's is sint", textureProblem(sampled, v).?.text());

    const storage: @FieldType(layout_mod.Binding, "storage_texture") = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D };
    try testing.expect(storageProblem(storage, view) == null);
    v = view;
    v.usage = c.WGPUTextureUsage_TextureBinding;
    try testing.expectEqualStrings("the view's usage lacks STORAGE_BINDING", storageProblem(storage, v).?.text());
    v = view;
    v.dimension = c.WGPUTextureViewDimension_3D;
    try testing.expectEqualStrings("the layout wants a 2d view and the view is 3d", storageProblem(storage, v).?.text());
    v = view;
    v.format = c.WGPUTextureFormat_RGBA8Unorm;
    try testing.expect(std.mem.startsWith(u8, storageProblem(storage, v).?.text(), "the layout's storage format is"));
    v = view;
    v.mip_count = 3;
    try testing.expectEqualStrings("a storage view has one mip level, not 3", storageProblem(storage, v).?.text());

    try testing.expect(samplerProblem(.filtering, false, true) == null);
    try testing.expect(samplerProblem(.filtering, false, false) == null);
    try testing.expect(samplerProblem(.non_filtering, false, false) == null);
    try testing.expect(samplerProblem(.comparison, true, false) == null);
    try testing.expect(samplerProblem(.comparison, true, true) == null);
    try testing.expect(samplerProblem(.non_filtering, false, true) != null);
    try testing.expect(samplerProblem(.filtering, true, false) != null);
    try testing.expect(samplerProblem(.comparison, false, false) != null);
}

test "texture usages per stage: sampled, read-only storage and writable storage" {
    const vis = c.WGPUShaderStage_Vertex | c.WGPUShaderStage_Fragment | c.WGPUShaderStage_Compute;
    const sampled: layout_mod.Entry = .{ .binding = 0, .visibility = vis, .kind = .{ .texture = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } } };
    const u = textureUsagesOf(sampled);
    try testing.expectEqual(@as(?state.TextureUsage, .sampled_vertex), u.vertex);
    try testing.expectEqual(@as(?state.TextureUsage, .sampled_fragment), u.fragment);
    try testing.expectEqual(@as(?state.TextureUsage, .sampled_compute), u.compute);
    var storage: layout_mod.Entry = .{ .binding = 0, .visibility = vis, .kind = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_ReadOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } } };
    var s = textureUsagesOf(storage);
    try testing.expectEqual(@as(?state.TextureUsage, .storage_read_vertex), s.vertex);
    try testing.expectEqual(@as(?state.TextureUsage, .storage_read_fragment), s.fragment);
    try testing.expectEqual(@as(?state.TextureUsage, .storage_read_compute), s.compute);
    for ([_]c.WGPUStorageTextureAccess{ c.WGPUStorageTextureAccess_WriteOnly, c.WGPUStorageTextureAccess_ReadWrite }) |access| {
        storage.kind.storage_texture.access = access;
        s = textureUsagesOf(storage);
        try testing.expectEqual(@as(?state.TextureUsage, .storage_write_fragment), s.fragment);
        try testing.expectEqual(@as(?state.TextureUsage, .storage_write_compute), s.compute);
    }
    storage.visibility = c.WGPUShaderStage_Compute;
    s = textureUsagesOf(storage);
    try testing.expect(s.vertex == null and s.fragment == null and s.compute != null);
}

/// A texture view of `tex` over the subresources given, for tests of the pure scope rules (nothing else reads it).
fn stubView(tex: *Texture, mip: u32, mips: u32, aspect: format.Aspect) TextureView {
    var v: TextureView = undefined;
    v.texture = tex;
    v.info = .{ .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D, .base_mip = mip, .mip_count = mips, .base_layer = 0, .layer_count = 1, .aspect = aspect, .usage = 0 };
    return v;
}

fn stubGroup(bound: []const Bound) BindGroup {
    var g: BindGroup = undefined;
    g.bound = bound;
    return g;
}

fn stubTexture(view: *TextureView, storage: bool, vis_compute: bool) Resource {
    const write: ?state.TextureUsage = if (vis_compute) .storage_write_compute else null;
    const read: ?state.TextureUsage = if (vis_compute) .sampled_compute else null;
    return .{ .texture = .{ .view = view, .storage = storage, .vertex = null, .fragment = null, .compute = if (storage) write else read } };
}

test "a texture subresource a dispatch writes may not be bound again, a disjoint one may" {
    var tex: Texture = undefined;
    var other: Texture = undefined;
    var mip0 = stubView(&tex, 0, 1, .all);
    var mip1 = stubView(&tex, 1, 1, .all);
    var both = stubView(&tex, 0, 2, .all);
    var elsewhere = stubView(&other, 0, 1, .all);
    const store0: Bound = .{ .binding = 0, .res = stubTexture(&mip0, true, true) };
    const read1: Bound = .{ .binding = 1, .res = stubTexture(&mip1, false, true) };
    const read_both: Bound = .{ .binding = 2, .res = stubTexture(&both, false, true) };
    const read_other: Bound = .{ .binding = 3, .res = stubTexture(&elsewhere, false, true) };
    const read_unseen: Bound = .{ .binding = 4, .res = .{ .texture = .{ .view = &both, .storage = false, .vertex = .sampled_vertex, .fragment = null, .compute = null } } };

    var g = stubGroup(&.{ store0, read1, read_other });
    try testing.expect(scopeConflict(&.{&g}, .compute) == null);
    g = stubGroup(&.{ store0, read_both });
    try testing.expectEqualStrings("binding 0 of group 0 writes a texture subresource that binding 2 of group 0 also binds in the same dispatch", scopeConflict(&.{&g}, .compute).?.text());
    // The same binding is not its own conflict, and a binding no stage of the dispatch sees does not count.
    g = stubGroup(&.{store0});
    try testing.expect(scopeConflict(&.{&g}, .compute) == null);
    g = stubGroup(&.{ store0, read_unseen });
    try testing.expect(scopeConflict(&.{&g}, .compute) == null);
    // Across groups, and reading alone never conflicts.
    var a = stubGroup(&.{store0});
    var b = stubGroup(&.{read_both});
    try testing.expect(std.mem.indexOf(u8, scopeConflict(&.{ &a, &b }, .compute).?.text(), "binding 2 of group 1") != null);
    a = stubGroup(&.{read1});
    try testing.expect(scopeConflict(&.{ &a, &b }, .compute) == null);
    // A depth-stencil texture's aspects are separate subresources.
    var depth = stubView(&tex, 0, 1, .depth);
    var stencil = stubView(&tex, 0, 1, .stencil);
    a = stubGroup(&.{.{ .binding = 0, .res = stubTexture(&depth, true, true) }});
    b = stubGroup(&.{.{ .binding = 0, .res = stubTexture(&stencil, false, true) }});
    try testing.expect(scopeConflict(&.{ &a, &b }, .compute) == null);
}

test "ranges overlap in mips, layers and aspects" {
    const r = struct {
        fn of(mip: u32, mips: u32, layer: u32, layers: u32, aspect: format.Aspect) Texture.SubRange {
            return .{ .mip = mip, .mips = mips, .layer = layer, .layers = layers, .aspect = aspect };
        }
    }.of;
    try testing.expect(rangesOverlap(r(0, 2, 0, 1, .all), r(1, 1, 0, 1, .all)));
    try testing.expect(!rangesOverlap(r(0, 1, 0, 1, .all), r(1, 1, 0, 1, .all)));
    try testing.expect(!rangesOverlap(r(1, 1, 0, 1, .all), r(0, 1, 0, 1, .all)));
    try testing.expect(rangesOverlap(r(0, 1, 0, 4, .all), r(0, 1, 3, 2, .all)));
    try testing.expect(!rangesOverlap(r(0, 1, 0, 4, .all), r(0, 1, 4, 2, .all)));
    try testing.expect(!rangesOverlap(r(0, 1, 4, 2, .all), r(0, 1, 0, 4, .all)));
    try testing.expect(!rangesOverlap(r(0, 1, 0, 1, .depth), r(0, 1, 0, 1, .stencil)));
    try testing.expect(rangesOverlap(r(0, 1, 0, 1, .depth), r(0, 1, 0, 1, .all)));
    try testing.expect(rangesOverlap(r(0, 1, 0, 1, .stencil), r(0, 1, 0, 1, .stencil)));
}

test "textures are counted once however often they are bound" {
    var a: Texture = undefined;
    var b: Texture = undefined;
    var va = stubView(&a, 0, 1, .all);
    var va2 = stubView(&a, 1, 1, .all);
    var vb = stubView(&b, 0, 1, .all);
    const x: Bound = .{ .binding = 0, .res = stubTexture(&va, false, true) };
    const y: Bound = .{ .binding = 1, .res = stubTexture(&va2, false, true) };
    const z: Bound = .{ .binding = 2, .res = stubTexture(&vb, false, true) };
    const buffer: Bound = .{ .binding = 3, .res = .{ .sampler = undefined } };
    const g1 = stubGroup(&.{ x, y, buffer });
    const g2 = stubGroup(&.{ z, x });
    try testing.expectEqual(@as(usize, 0), textureCount(&.{}));
    try testing.expectEqual(@as(usize, 1), textureCount(&.{&g1}));
    try testing.expectEqual(@as(usize, 2), textureCount(&.{ &g1, &g2 }));
    try testing.expectEqual(@as(usize, 2), textureCount(&.{ &g2, &g1 }));
}

test "a texture view binding's usages are those of the stages that see it" {
    var tex: Texture = undefined;
    var v = stubView(&tex, 2, 3, .stencil);
    const t_binding: TextureBinding = .{ .view = &v, .storage = true, .vertex = .storage_read_vertex, .fragment = .storage_write_fragment, .compute = null };
    var render = t_binding.usages(.render);
    try testing.expectEqual(@as(usize, 2), render.count());
    try testing.expect(render.contains(.storage_read_vertex) and render.contains(.storage_write_fragment));
    try testing.expectEqual(@as(usize, 0), t_binding.usages(.compute).count());
    try testing.expect(t_binding.writesIn(.render));
    try testing.expect(!t_binding.writesIn(.compute));
    const range = t_binding.range();
    try testing.expectEqual(@as(u32, 2), range.mip);
    try testing.expectEqual(@as(u32, 3), range.mips);
    try testing.expectEqual(format.Aspect.stencil, range.aspect);
}
