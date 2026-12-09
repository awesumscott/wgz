//! Bind group layouts and pipeline layouts, and the pure rules around them: reading a layout entry, the validation of a
//! layout, the derivation of an auto layout from reflection, and what a shader's resource needs of a layout
//! (`docs/design/vulkan-backend.md`, "Shaders"). A layout entry is `Entry`, plain data that compares with `std.meta.eql`; two
//! layouts with equal entries are group-equivalent, which is also what Vulkan calls identically defined.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const hal = @import("hal.zig");
const object = @import("object.zig");
const carray = @import("carray.zig");
const events = @import("events.zig");
const errors = @import("errors.zig");
const format = @import("format.zig");
const adapter_mod = @import("adapter.zig");
const device_mod = @import("device.zig");

const Allocator = std.mem.Allocator;
const Device = device_mod.Device;

/// The most bind groups a layout has: `maxBindGroups` is capped at this.
pub const max_groups = 8;

/// What a buffer binding is for.
pub const BufferKind = enum { uniform, storage, read_only_storage };

/// What a sampler binding accepts.
pub const SamplerKind = enum { filtering, non_filtering, comparison };

/// What a layout entry binds.
pub const Binding = union(enum) {
    buffer: struct { kind: BufferKind, min_size: u64 },
    sampler: SamplerKind,
    texture: struct { sample_type: c.WGPUTextureSampleType, dimension: c.WGPUTextureViewDimension, multisampled: bool },
    storage_texture: struct { access: c.WGPUStorageTextureAccess, format: c.WGPUTextureFormat, dimension: c.WGPUTextureViewDimension },

    /// The index into the five descriptor counts (`Counts`) the binding counts under.
    pub fn countIndex(self: Binding) usize {
        return switch (self) {
            .buffer => |b| if (b.kind == .uniform) 0 else 1,
            .sampler => 2,
            .texture => 3,
            .storage_texture => 4,
        };
    }
};

/// One binding of a layout.
pub const Entry = struct {
    binding: u32,
    /// `WGPUShaderStage` bits.
    visibility: u64,
    kind: Binding,
    /// The elements of a binding array (`bindingArraySize`), which take the bindings from `binding` on: element `k` is bound with
    /// a bind group entry of binding `binding + k`. 1 for any other entry.
    count: u32 = 1,
};

/// Descriptors by type: uniform buffers, storage buffers, samplers, sampled textures, storage textures. The same order as the
/// per-stage limits, and as the sizes of a descriptor pool.
pub const Counts = [5]u32;

/// The stage bits a layout entry may be visible to.
const stage_bits: u64 = c.WGPUShaderStage_Vertex | c.WGPUShaderStage_Fragment | c.WGPUShaderStage_Compute;

/// The descriptors `entries` hold, by type: a binding array holds one per element.
pub fn countsOf(entries: []const Entry) Counts {
    var n: Counts = @splat(0);
    for (entries) |e| n[e.kind.countIndex()] += e.count;
    return n;
}

/// The descriptors `entries` hold in all, one per binding and per element of a binding array.
pub fn slotCount(entries: []const Entry) usize {
    var n: usize = 0;
    for (entries) |e| n += e.count;
    return n;
}

// ---------------------------------------------------------------- entries from descriptors

/// What reading one `WGPUBindGroupLayoutEntry` gave.
pub const Read = union(enum) { ok: Entry, bad: events.Message };

/// The entry a descriptor entry names. Exactly one of its buffer, sampler, texture and storage texture members must be in use
/// (type other than `BindingNotUsed`); `Undefined` types take WebGPU's defaults.
pub fn entryFrom(e: *const c.WGPUBindGroupLayoutEntry) Read {
    const buffer_used = e.buffer.type != c.WGPUBufferBindingType_BindingNotUsed;
    const sampler_used = e.sampler.type != c.WGPUSamplerBindingType_BindingNotUsed;
    const texture_used = e.texture.sampleType != c.WGPUTextureSampleType_BindingNotUsed;
    const storage_used = e.storageTexture.access != c.WGPUStorageTextureAccess_BindingNotUsed;
    const used = @as(u32, @intFromBool(buffer_used)) + @intFromBool(sampler_used) + @intFromBool(texture_used) + @intFromBool(storage_used);
    if (used != 1) return .{ .bad = .print("binding {d} must have exactly one of buffer, sampler, texture and storageTexture set, not {d}", .{ e.binding, used }) };
    if (e.visibility & ~stage_bits != 0) return .{ .bad = .print("binding {d} has visibility bits 0x{x} that name no shader stage", .{ e.binding, e.visibility }) };
    const kind: Binding = if (buffer_used) blk: {
        if (e.buffer.hasDynamicOffset != 0) return .{ .bad = .print("binding {d} has a dynamic offset, which the port does not support yet", .{e.binding}) };
        break :blk .{ .buffer = .{ .kind = switch (e.buffer.type) {
            c.WGPUBufferBindingType_Undefined, c.WGPUBufferBindingType_Uniform => .uniform,
            c.WGPUBufferBindingType_Storage => .storage,
            c.WGPUBufferBindingType_ReadOnlyStorage => .read_only_storage,
            else => return .{ .bad = .print("binding {d} has the unknown buffer binding type {d}", .{ e.binding, e.buffer.type }) },
        }, .min_size = e.buffer.minBindingSize } };
    } else if (sampler_used) .{ .sampler = switch (e.sampler.type) {
        c.WGPUSamplerBindingType_Undefined, c.WGPUSamplerBindingType_Filtering => .filtering,
        c.WGPUSamplerBindingType_NonFiltering => .non_filtering,
        c.WGPUSamplerBindingType_Comparison => .comparison,
        else => return .{ .bad = .print("binding {d} has the unknown sampler binding type {d}", .{ e.binding, e.sampler.type }) },
    } } else if (texture_used) blk: {
        const sample_type: c.WGPUTextureSampleType = switch (e.texture.sampleType) {
            c.WGPUTextureSampleType_Undefined => c.WGPUTextureSampleType_Float,
            c.WGPUTextureSampleType_Float, c.WGPUTextureSampleType_UnfilterableFloat, c.WGPUTextureSampleType_Depth, c.WGPUTextureSampleType_Sint, c.WGPUTextureSampleType_Uint => e.texture.sampleType,
            else => return .{ .bad = .print("binding {d} has the unknown texture sample type {d}", .{ e.binding, e.texture.sampleType }) },
        };
        break :blk .{ .texture = .{ .sample_type = sample_type, .dimension = viewDimension(e.texture.viewDimension) orelse return .{ .bad = .print("binding {d} has the unknown view dimension {d}", .{ e.binding, e.texture.viewDimension }) }, .multisampled = e.texture.multisampled != 0 } };
    } else blk: {
        const access: c.WGPUStorageTextureAccess = switch (e.storageTexture.access) {
            c.WGPUStorageTextureAccess_Undefined => c.WGPUStorageTextureAccess_WriteOnly,
            c.WGPUStorageTextureAccess_WriteOnly, c.WGPUStorageTextureAccess_ReadOnly, c.WGPUStorageTextureAccess_ReadWrite => e.storageTexture.access,
            else => return .{ .bad = .print("binding {d} has the unknown storage texture access {d}", .{ e.binding, e.storageTexture.access }) },
        };
        if (e.storageTexture.format == c.WGPUTextureFormat_Undefined) return .{ .bad = .print("binding {d} is a storage texture and needs a format", .{e.binding}) };
        break :blk .{ .storage_texture = .{ .access = access, .format = e.storageTexture.format, .dimension = viewDimension(e.storageTexture.viewDimension) orelse return .{ .bad = .print("binding {d} has the unknown view dimension {d}", .{ e.binding, e.storageTexture.viewDimension }) } } };
    };
    // A binding array holds single-sampled textures or samplers that do not compare: what an unbound element can be read as.
    const count = @max(e.bindingArraySize, 1);
    const array_ok = switch (kind) {
        .texture => |t| !t.multisampled,
        .sampler => |s| s != .comparison,
        else => false,
    };
    if (count > 1 and !array_ok) return .{ .bad = .print("binding {d} is a binding array of {s}, but a binding array holds only single-sampled textures and samplers that do not compare", .{ e.binding, arrayKindName(kind) }) };
    return .{ .ok = .{ .binding = e.binding, .visibility = e.visibility, .kind = kind, .count = count } };
}

fn arrayKindName(kind: Binding) []const u8 {
    return switch (kind) {
        .buffer => "buffers",
        .sampler => "comparison samplers",
        .texture => "multisampled textures",
        .storage_texture => "storage textures",
    };
}

/// A view dimension with `Undefined` read as 2D; null for a value that names none.
fn viewDimension(d: c.WGPUTextureViewDimension) ?c.WGPUTextureViewDimension {
    const dimension_2d: c.WGPUTextureViewDimension = c.WGPUTextureViewDimension_2D;
    return switch (d) {
        c.WGPUTextureViewDimension_Undefined => dimension_2d,
        c.WGPUTextureViewDimension_1D, c.WGPUTextureViewDimension_2D, c.WGPUTextureViewDimension_2DArray, c.WGPUTextureViewDimension_Cube, c.WGPUTextureViewDimension_CubeArray, c.WGPUTextureViewDimension_3D => d,
        else => null,
    };
}

// ---------------------------------------------------------------- layout validation

/// The per-stage limit of each descriptor count, in the order of `Counts`.
fn stageLimits(l: *const c.WGPULimits) Counts {
    return .{ l.maxUniformBuffersPerShaderStage, l.maxStorageBuffersPerShaderStage, l.maxSamplersPerShaderStage, l.maxSampledTexturesPerShaderStage, l.maxStorageTexturesPerShaderStage };
}

const count_names = [5][]const u8{ "uniform buffers", "storage buffers", "samplers", "sampled textures", "storage textures" };
const limit_names = [5][]const u8{ "maxUniformBuffersPerShaderStage", "maxStorageBuffersPerShaderStage", "maxSamplersPerShaderStage", "maxSampledTexturesPerShaderStage", "maxStorageTexturesPerShaderStage" };
const stage_names = [3][]const u8{ "vertex", "fragment", "compute" };
const stages = [3]u64{ c.WGPUShaderStage_Vertex, c.WGPUShaderStage_Fragment, c.WGPUShaderStage_Compute };

/// Why the bindings of the layout groups `groups` (one group for a bind group layout) are too many for one stage, or null.
fn stageCountProblem(groups: []const []const Entry, limits: *const c.WGPULimits) ?events.Message {
    const max = stageLimits(limits);
    for (stages, stage_names) |stage, name| {
        var n: Counts = @splat(0);
        for (groups) |entries| for (entries) |e| {
            if (e.visibility & stage != 0) n[e.kind.countIndex()] += e.count;
        };
        for (n, max, 0..) |have, allowed, i| {
            if (have > allowed) return .print("{d} {s} are visible to the {s} stage, above {s} {d}", .{ have, count_names[i], name, limit_names[i], allowed });
        }
    }
    return null;
}

/// Why `entries` make no bind group layout on a device with `limits`, or null: the structural problems always (`entries` sorted by
/// binding, so a repeat, or a binding among a binding array's, is a neighbour), the WebGPU rules in validating builds.
pub fn layoutProblem(entries: []const Entry, limits: *const c.WGPULimits) ?events.Message {
    if (entries.len > 1) for (entries[1..], 0..) |e, i| {
        const prev = entries[i];
        if (e.binding == prev.binding) return .print("binding {d} appears twice", .{e.binding});
        if (e.binding - prev.binding < prev.count) return .print("binding {d} is one of the binding array at binding {d}, which takes bindings {d} to {d}", .{ e.binding, prev.binding, prev.binding, @as(u64, prev.binding) + prev.count - 1 });
    };
    // A binding array's descriptors are the driver's count of them, so its size and its stage's total are bounded in every build.
    var arrays = false;
    for (entries) |e| if (e.count > 1) {
        arrays = true;
        if (@as(u64, e.binding) + e.count > limits.maxBindingsPerBindGroup) return .print("binding {d} is not below maxBindingsPerBindGroup {d}", .{ @as(u64, e.binding) + e.count - 1, limits.maxBindingsPerBindGroup });
    };
    if (!errors.validation) return if (arrays) stageCountProblem(&.{entries}, limits) else null;
    if (entries.len > limits.maxBindingsPerBindGroup) return .print("{d} bindings are above maxBindingsPerBindGroup {d}", .{ entries.len, limits.maxBindingsPerBindGroup });
    for (entries) |e| {
        if (@as(u64, e.binding) + e.count > limits.maxBindingsPerBindGroup) return .print("binding {d} is not below maxBindingsPerBindGroup {d}", .{ @as(u64, e.binding) + e.count - 1, limits.maxBindingsPerBindGroup });
        const vertex = e.visibility & c.WGPUShaderStage_Vertex != 0;
        switch (e.kind) {
            .buffer => |b| if (vertex and b.kind == .storage) return .print("binding {d} is a read-write storage buffer visible to the vertex stage", .{e.binding}),
            .storage_texture => |t| if (vertex and t.access != c.WGPUStorageTextureAccess_ReadOnly) return .print("binding {d} is a writable storage texture visible to the vertex stage", .{e.binding}),
            else => {},
        }
    }
    return stageCountProblem(&.{entries}, limits);
}

/// Why a storage texture entry of `entries` names a format that cannot be a storage binding on a device with `features`, or null.
/// Checked in validating builds, by a bind group layout and by the layout derived for a pipeline.
pub fn storageFormatProblem(entries: []const Entry, features: adapter_mod.FeatureSet) ?events.Message {
    if (!errors.validation) return null;
    for (entries) |e| {
        if (e.kind != .storage_texture) continue;
        const spec = format.spec(e.kind.storage_texture.format) orelse return .print("binding {d} has the storage texture format {d}, which the port does not know", .{ e.binding, e.kind.storage_texture.format });
        if (!format.storageAllowed(spec, features)) return .print("binding {d} is a {s} storage texture, which this device cannot use as one", .{ e.binding, spec.name });
        switch (format.storageAccess(spec, features)) {
            .all => {},
            .read_or_write => if (e.kind.storage_texture.access == c.WGPUStorageTextureAccess_ReadWrite) return .print("binding {d} is a {s} storage texture, which allows no read-write access", .{ e.binding, spec.name }),
            .write_only => if (e.kind.storage_texture.access != c.WGPUStorageTextureAccess_WriteOnly) return .print("binding {d} is a {s} storage texture, which allows only write-only access", .{ e.binding, spec.name }),
        }
    }
    return null;
}

/// Why `entries` need a feature the device lacks, or null: a binding array needs `binding_arrays`. Kept in every build, since the
/// backend's layout would need the device feature.
pub fn arrayFeatureProblem(entries: []const Entry, features: adapter_mod.FeatureSet) ?events.Message {
    if (features.contains(.binding_arrays)) return null;
    for (entries) |e| if (e.count > 1) return .print("binding {d} is a binding array, which needs the feature binding_arrays, which the device was not created with", .{e.binding});
    return null;
}

/// Why the layouts `groups` make no pipeline layout on a device with `limits`, or null.
pub fn pipelineLayoutProblem(groups: []const []const Entry, limits: *const c.WGPULimits) ?events.Message {
    if (groups.len > limits.maxBindGroups) return .print("{d} bind group layouts are above maxBindGroups {d}", .{ groups.len, limits.maxBindGroups });
    if (!errors.validation) {
        for (groups) |entries| for (entries) |e| if (e.count > 1) return stageCountProblem(groups, limits);
        return null;
    }
    return stageCountProblem(groups, limits);
}

/// Whether two layouts are group-equivalent: the same entries.
pub fn equivalent(a: []const Entry, b: []const Entry) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

fn entryLess(_: void, a: Entry, b: Entry) bool {
    return a.binding < b.binding;
}

/// Sorts `entries` by binding.
pub fn sortEntries(entries: []Entry) void {
    std.mem.sortUnstable(Entry, entries, {}, entryLess);
}

/// The entry of the sorted `entries` that binding `binding` belongs to (its own, or a binding array's whose bindings it is among)
/// and the element it is of that entry, or null.
pub fn findElement(entries: []const Entry, binding: u32) ?struct { index: usize, element: u32 } {
    // The last entry at or below `binding`.
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (entries[mid].binding <= binding) lo = mid + 1 else hi = mid;
    }
    if (lo == 0) return null;
    const e = entries[lo - 1];
    if (binding - e.binding >= e.count) return null;
    return .{ .index = lo - 1, .element = binding - e.binding };
}

/// The entry for `binding` in the sorted `entries`, or null.
pub fn find(entries: []const Entry, binding: u32) ?*const Entry {
    var lo: usize = 0;
    var hi: usize = entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (entries[mid].binding == binding) return &entries[mid];
        if (entries[mid].binding < binding) lo = mid + 1 else hi = mid;
    }
    return null;
}

// ---------------------------------------------------------------- reflection

/// The layout entry a reflected resource needs when nothing else says (an auto layout), visible to `visibility`.
pub fn entryOfResource(r: *const abi.WgzResource, visibility: u64) Entry {
    const kind: Binding = switch (r.kind) {
        .uniform_buffer => .{ .buffer = .{ .kind = .uniform, .min_size = r.min_binding_size } },
        .storage_buffer => .{ .buffer = .{ .kind = .storage, .min_size = r.min_binding_size } },
        .read_only_storage_buffer => .{ .buffer = .{ .kind = .read_only_storage, .min_size = r.min_binding_size } },
        .filtering_sampler => .{ .sampler = .filtering },
        .comparison_sampler => .{ .sampler = .comparison },
        .sampled_texture => .{ .texture = .{ .sample_type = r.sample_type, .dimension = r.view_dimension, .multisampled = r.multisampled != 0 } },
        .storage_texture => .{ .storage_texture = .{ .access = r.storage_access, .format = r.storage_format, .dimension = r.view_dimension } },
    };
    return .{ .binding = r.binding, .visibility = visibility, .kind = kind, .count = r.count };
}

/// One stage of a pipeline, for deriving an auto layout.
pub const StageUse = struct {
    /// The `WGPUShaderStage` bit.
    stage: u64,
    resources: []const abi.WgzResource,
};

/// What `deriveAuto` made.
pub const Derived = union(enum) {
    /// Entries per group, groups below the highest used one included (empty where nothing is bound), each sorted by binding.
    groups: []const []const Entry,
    bad: events.Message,
};

/// The auto layout of a pipeline whose stages are `uses`: the union of what they bind, per group, visible to the stages that use
/// each binding. Buffers get their type and minimum size (the larger of the stages'), textures their reflected sample type, view
/// dimension and multisampling, storage textures format, access and dimension, samplers `filtering` or `comparison`. Everything is
/// allocated from `arena`.
pub fn deriveAuto(arena: Allocator, uses: []const StageUse, max_bind_groups: u32) Allocator.Error!Derived {
    var highest: ?u32 = null;
    for (uses) |u| for (u.resources) |r| {
        highest = @max(highest orelse 0, r.group);
    };
    const count: usize = if (highest) |h| h + 1 else 0;
    if (count > max_bind_groups) return .{ .bad = .print("group {d} is not below maxBindGroups {d}", .{ highest.?, max_bind_groups }) };
    const lists = try arena.alloc(std.ArrayList(Entry), count);
    for (lists) |*l| l.* = .empty;
    for (uses) |u| for (u.resources) |*r| {
        const list = &lists[r.group];
        const want = entryOfResource(r, u.stage);
        const existing = for (list.items) |*have| {
            if (have.binding == r.binding) break have;
        } else null;
        if (existing) |have| {
            have.kind = merged(have.kind, want.kind) orelse return .{ .bad = .print("binding {d} of group {d} is used as different kinds of resource by the stages", .{ r.binding, r.group }) };
            if (have.count != want.count) return .{ .bad = .print("binding {d} of group {d} is a binding array of {d} in one stage and of {d} in another", .{ r.binding, r.group, have.count, want.count }) };
            have.visibility |= u.stage;
        } else try list.append(arena, want);
    };
    const groups = try arena.alloc([]const Entry, count);
    for (lists, groups) |*l, *g| {
        sortEntries(l.items);
        g.* = l.items;
    }
    return .{ .groups = groups };
}

/// One binding as two stages use it, merged as WebGPU's default pipeline layout does, or null when they conflict: buffers take
/// the larger minimum size, `float` and `unfilterable-float` textures become `float`, and a write-only storage texture meeting a
/// read-write one becomes read-write (read-only meets only read-only).
fn merged(a: Binding, b: Binding) ?Binding {
    const float = c.WGPUTextureSampleType_Float;
    const unfilterable = c.WGPUTextureSampleType_UnfilterableFloat;
    if (a == .buffer and b == .buffer) {
        if (a.buffer.kind != b.buffer.kind) return null;
        var out = a;
        out.buffer.min_size = @max(a.buffer.min_size, b.buffer.min_size);
        return out;
    }
    if (a == .texture and b == .texture) {
        const ta = a.texture;
        const tb = b.texture;
        if (ta.dimension != tb.dimension or ta.multisampled != tb.multisampled) return null;
        if (ta.sample_type == tb.sample_type) return a;
        const floats = (ta.sample_type == float or ta.sample_type == unfilterable) and (tb.sample_type == float or tb.sample_type == unfilterable);
        if (!floats) return null;
        var out = a;
        out.texture.sample_type = float;
        return out;
    }
    if (a == .storage_texture and b == .storage_texture) {
        const sa = a.storage_texture;
        const sb = b.storage_texture;
        if (sa.format != sb.format or sa.dimension != sb.dimension) return null;
        if (sa.access == sb.access) return a;
        const read_only = c.WGPUStorageTextureAccess_ReadOnly;
        if (sa.access == read_only or sb.access == read_only) return null;
        var out = a;
        out.storage_texture.access = c.WGPUStorageTextureAccess_ReadWrite;
        return out;
    }
    return if (std.meta.eql(a, b)) a else null;
}

/// Why the layout `groups` cannot serve resource `r` of an entry point of stage `stage`, or null: the binding must be there, visible
/// to the stage, of the kind the shader declares.
pub fn resourceProblem(groups: []const []const Entry, stage: u64, r: *const abi.WgzResource) ?events.Message {
    if (r.group >= groups.len) return .print("the shader uses group {d}, but the pipeline layout has {d} bind group layouts", .{ r.group, groups.len });
    const e = find(groups[r.group], r.binding) orelse return .print("the shader uses binding {d} of group {d}, which the bind group layout does not have", .{ r.binding, r.group });
    if (e.visibility & stage == 0) return .print("binding {d} of group {d} is not visible to the shader's stage", .{ r.binding, r.group });
    const want = entryOfResource(r, stage).kind;
    const ok = switch (want) {
        .buffer => |w| e.kind == .buffer and e.kind.buffer.kind == w.kind and (e.kind.buffer.min_size == 0 or e.kind.buffer.min_size >= w.min_size),
        .sampler => |w| e.kind == .sampler and (if (w == .comparison) e.kind.sampler == .comparison else e.kind.sampler != .comparison),
        .texture => |w| e.kind == .texture and textureFits(e.kind.texture.sample_type, w.sample_type) and e.kind.texture.dimension == w.dimension and e.kind.texture.multisampled == w.multisampled,
        .storage_texture => |w| e.kind == .storage_texture and std.meta.eql(e.kind.storage_texture, w),
    };
    if (!ok) return .print("binding {d} of group {d} is declared by the shader as {s}, which the bind group layout's {s} does not match", .{ r.binding, r.group, @tagName(want), @tagName(e.kind) });
    return null;
}

/// Why the layout `groups` cannot serve resource `r` for its number of elements, or null: a binding array of the shader needs one
/// of as many elements, and a single binding a single entry. Kept in every build: the shader reaches as many descriptors as it
/// declares. A binding the layout does not have is `resourceProblem`'s.
pub fn countProblem(groups: []const []const Entry, r: *const abi.WgzResource) ?events.Message {
    if (r.group >= groups.len) return null;
    const e = find(groups[r.group], r.binding) orelse return null;
    if (e.count == r.count) return null;
    return .print("binding {d} of group {d} has {d} elements in the shader and {d} in the bind group layout", .{ r.binding, r.group, r.count, e.count });
}

/// Why the layout `groups` cannot serve the texture and sampler pair `p` (which the shader samples together), or null: a filtering
/// sampler may not sample an `unfilterable-float` texture (WebGPU, "validating shader binding"; wgpu's `FilteringError::Float`). The
/// bindings themselves are `resourceProblem`'s to check, so a pair whose entries are missing or of other kinds is not this check's.
pub fn pairProblem(groups: []const []const Entry, p: abi.WgzSamplePair) ?events.Message {
    if (p.texture_group >= groups.len or p.sampler_group >= groups.len) return null;
    const t = find(groups[p.texture_group], p.texture_binding) orelse return null;
    const s = find(groups[p.sampler_group], p.sampler_binding) orelse return null;
    if (t.kind != .texture or s.kind != .sampler) return null;
    if (t.kind.texture.sample_type == c.WGPUTextureSampleType_UnfilterableFloat and s.kind.sampler == .filtering) {
        return .print("the shader samples the unfilterable-float texture at binding {d} of group {d} with the filtering sampler at binding {d} of group {d}", .{ p.texture_binding, p.texture_group, p.sampler_binding, p.sampler_group });
    }
    return null;
}

/// Whether a texture layout entry of sample type `have` serves a shader texture of `want`: an `f32` texture (reflected `float` when
/// sampled, `unfilterable-float` when only loaded) takes both float types.
fn textureFits(have: c.WGPUTextureSampleType, want: c.WGPUTextureSampleType) bool {
    const float = c.WGPUTextureSampleType_Float;
    const unfilterable = c.WGPUTextureSampleType_UnfilterableFloat;
    if (want == float or want == unfilterable) return have == float or have == unfilterable;
    return have == want;
}

// ---------------------------------------------------------------- objects

/// A bind group layout.
pub const BindGroupLayout = struct {
    object: object.Object,
    device: *Device,
    /// The entries, sorted by binding (empty for an invalid layout).
    entries: []const Entry = &.{},
    /// The backend's layout; null for an invalid one.
    hal: ?hal.BindGroupLayout = null,

    pub const kind: object.Kind = .bind_group_layout;

    /// A layout for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUBindGroupLayoutDescriptor) Allocator.Error!*BindGroupLayout {
        const self = try dev.gpa().create(BindGroupLayout);
        self.* = .{ .object = .init(.bind_group_layout), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, "wgpuDeviceCreateBindGroupLayout", "out of memory", .{});
        };
        return self;
    }

    fn build(self: *BindGroupLayout, desc: *const c.WGPUBindGroupLayoutDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const gpa = dev.gpa();
        const list = try gpa.alloc(Entry, desc.entryCount);
        errdefer gpa.free(list);
        for (carray.slice(desc.entries, desc.entryCount), list) |*e, *out| switch (entryFrom(e)) {
            .ok => |entry| out.* = entry,
            .bad => |m| {
                dev.fail(.validation, "wgpuDeviceCreateBindGroupLayout", "{s}", .{m.text()});
                return error.Invalid;
            },
        };
        sortEntries(list);
        if (layoutProblem(list, &dev.limits) orelse storageFormatProblem(list, dev.features) orelse arrayFeatureProblem(list, dev.features)) |m| {
            dev.fail(.validation, "wgpuDeviceCreateBindGroupLayout", "{s}", .{m.text()});
            return error.Invalid;
        }
        try self.make(list, "wgpuDeviceCreateBindGroupLayout");
    }

    /// A layout holding `entries` (sorted, already valid; taken over on success and freed on failure), with one reference.
    pub fn createFrom(dev: *Device, entries: []Entry, comptime op: []const u8) Allocator.Error!*BindGroupLayout {
        const self = dev.gpa().create(BindGroupLayout) catch |e| {
            dev.gpa().free(entries);
            return e;
        };
        self.* = .{ .object = .init(.bind_group_layout), .device = dev };
        object.retain(dev);
        self.make(entries, op) catch {
            dev.gpa().free(entries);
            self.object.setState(.invalid);
        };
        return self;
    }

    /// An invalid layout (what `GetBindGroupLayout` gives for an index out of range).
    pub fn createInvalid(dev: *Device) Allocator.Error!*BindGroupLayout {
        const self = try dev.gpa().create(BindGroupLayout);
        self.* = .{ .object = .init(.bind_group_layout), .device = dev };
        self.object.setState(.invalid);
        object.retain(dev);
        return self;
    }

    /// Makes the backend's layout for `list` and takes it over on success (on failure the caller still owns it); a creation failure
    /// is reported as an error of the call `op`.
    fn make(self: *BindGroupLayout, list: []Entry, comptime op: []const u8) !void {
        const dev = self.device;
        const made = dev.hal.createBindGroupLayout(list) catch |e| {
            if (e != error.OutOfMemory) dev.failCreation(op, "bind group layout", e);
            return e;
        };
        self.entries = list;
        self.hal = made;
    }

    /// Frees the layout.
    pub fn destroy(self: *BindGroupLayout) void {
        const dev = self.device;
        if (self.hal) |l| dev.hal.destroyBindGroupLayout(l);
        dev.gpa().free(self.entries);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// The descriptors one set of this layout holds, by type.
    pub fn counts(self: *const BindGroupLayout) Counts {
        return countsOf(self.entries);
    }

    /// Why a call cannot use this layout because of its state, or null.
    pub fn stateProblem(self: *const BindGroupLayout) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the bind group layout is invalid";
    }
};

/// The bytes of immediates a pipeline layout may have: WebGPU's default `maxImmediateSize`, fixed by wgz
/// (docs/design/native-features.md, "Query and degrade").
pub const max_immediate_size: u32 = 64;

/// Why a pipeline layout cannot have `size` bytes of immediates on a device with `features`, or null.
pub fn immediateSizeProblem(size: u32, features: adapter_mod.FeatureSet) ?events.Message {
    if (size == 0) return null;
    if (!features.contains(.immediates)) return .print("an immediate size of {d} needs the feature immediates, which the device was not created with", .{size});
    if (size > max_immediate_size or size % 4 != 0) return .print("the immediate size {d} is not a multiple of 4 up to {d}", .{ size, max_immediate_size });
    return null;
}

/// A pipeline layout: bind group layouts in group order, and the bytes of immediates.
pub const PipelineLayout = struct {
    object: object.Object,
    device: *Device,
    /// A reference on each (empty for an invalid layout).
    groups: []const *BindGroupLayout = &.{},
    /// The bytes of immediates its pipelines may read (0 for none).
    immediate_size: u32 = 0,
    /// The backend's layout; null for an invalid one.
    hal: ?hal.PipelineLayout = null,

    pub const kind: object.Kind = .pipeline_layout;

    /// A layout for `desc`: valid, or invalid after reporting why. Only failing to allocate the struct itself fails.
    pub fn create(dev: *Device, desc: *const c.WGPUPipelineLayoutDescriptor) Allocator.Error!*PipelineLayout {
        const self = try dev.gpa().create(PipelineLayout);
        self.* = .{ .object = .init(.pipeline_layout), .device = dev };
        object.retain(dev);
        self.build(desc) catch |e| {
            self.object.setState(.invalid);
            if (e == error.OutOfMemory) dev.fail(.out_of_memory, "wgpuDeviceCreatePipelineLayout", "out of memory", .{});
        };
        return self;
    }

    fn build(self: *PipelineLayout, desc: *const c.WGPUPipelineLayoutDescriptor) !void {
        const dev = self.device;
        if (dev.isLost()) return error.Lost;
        const gpa = dev.gpa();
        const list = try gpa.alloc(*BindGroupLayout, desc.bindGroupLayoutCount);
        defer gpa.free(list);
        var entries: [max_groups][]const Entry = undefined;
        if (desc.bindGroupLayoutCount > entries.len) {
            dev.fail(.validation, "wgpuDeviceCreatePipelineLayout", "{d} bind group layouts are above maxBindGroups {d}", .{ desc.bindGroupLayoutCount, dev.limits.maxBindGroups });
            return error.Invalid;
        }
        const handles = carray.slice(desc.bindGroupLayouts, desc.bindGroupLayoutCount);
        for (handles, list, 0..) |handle, *out, i| {
            const l = object.cast(BindGroupLayout, handle, "wgpuDeviceCreatePipelineLayout");
            if (l.device != dev) {
                dev.fail(.validation, "wgpuDeviceCreatePipelineLayout", "bind group layout {d} belongs to another device", .{i});
                return error.Invalid;
            }
            if (l.stateProblem()) |m| {
                dev.fail(.validation, "wgpuDeviceCreatePipelineLayout", "bind group layout {d}: {s}", .{ i, m });
                return error.Invalid;
            }
            out.* = l;
            entries[i] = l.entries;
        }
        if (pipelineLayoutProblem(entries[0..list.len], &dev.limits)) |m| {
            dev.fail(.validation, "wgpuDeviceCreatePipelineLayout", "{s}", .{m.text()});
            return error.Invalid;
        }
        // Kept in every build: the backend's layout is made with this many bytes of push constants or root constants.
        if (immediateSizeProblem(desc.immediateSize, dev.features)) |m| {
            dev.fail(.validation, "wgpuDeviceCreatePipelineLayout", "{s}", .{m.text()});
            return error.Invalid;
        }
        self.immediate_size = desc.immediateSize;
        try self.make(list, "wgpuDeviceCreatePipelineLayout");
    }

    /// A layout over `list`, which stay owned by the caller (the layout takes its own references), with `immediate_size` bytes of
    /// immediates (checked by the caller); one reference.
    pub fn createFrom(dev: *Device, list: []const *BindGroupLayout, immediate_size: u32, comptime op: []const u8) Allocator.Error!*PipelineLayout {
        const self = try dev.gpa().create(PipelineLayout);
        self.* = .{ .object = .init(.pipeline_layout), .device = dev, .immediate_size = immediate_size };
        object.retain(dev);
        self.make(list, op) catch {
            self.object.setState(.invalid);
        };
        return self;
    }

    fn make(self: *PipelineLayout, list: []const *BindGroupLayout, comptime op: []const u8) !void {
        const dev = self.device;
        const gpa = dev.gpa();
        const own = try gpa.alloc(*BindGroupLayout, list.len);
        errdefer gpa.free(own);
        @memcpy(own, list);
        const made = dev.hal.createPipelineLayout(list, self.immediate_size) catch |e| {
            if (e != error.OutOfMemory) dev.failCreation(op, "pipeline layout", e);
            return e;
        };
        for (list) |l| object.retain(l);
        self.groups = own;
        self.hal = made;
    }

    /// Frees the layout and drops its references.
    pub fn destroy(self: *PipelineLayout) void {
        const dev = self.device;
        if (self.hal) |l| dev.hal.destroyPipelineLayout(l);
        for (self.groups) |g| object.release(g);
        dev.gpa().free(self.groups);
        self.object.poison();
        dev.gpa().destroy(self);
        object.release(dev);
    }

    /// Why a call cannot use this layout because of its state, or null.
    pub fn stateProblem(self: *const PipelineLayout) ?[]const u8 {
        return if (self.object.state() == .valid) null else "the pipeline layout is invalid";
    }

    /// The entries of each group, for the rules that take them (at most `max_groups`).
    pub fn entriesInto(self: *const PipelineLayout, out: *[max_groups][]const Entry) []const []const Entry {
        for (self.groups, 0..) |g, i| out[i] = g.entries;
        return out[0..self.groups.len];
    }
};

// ---------------------------------------------------------------- tests

const testing = std.testing;

fn uniform(binding: u32, visibility: u64) Entry {
    return .{ .binding = binding, .visibility = visibility, .kind = .{ .buffer = .{ .kind = .uniform, .min_size = 0 } } };
}

fn storage(binding: u32, visibility: u64, kind_: BufferKind) Entry {
    return .{ .binding = binding, .visibility = visibility, .kind = .{ .buffer = .{ .kind = kind_, .min_size = 0 } } };
}

fn resource(group: u32, binding: u32, kind_: abi.ResourceKind) abi.WgzResource {
    return .{ .group = group, .binding = binding, .kind = kind_, .min_binding_size = 0, .sample_type = 0, .view_dimension = 0, .multisampled = 0, .storage_format = 0, .storage_access = 0 };
}

fn limitsOf() c.WGPULimits {
    return @import("adapter.zig").defaultLimits();
}

const compute_stage: u64 = c.WGPUShaderStage_Compute;
const vertex_stage: u64 = c.WGPUShaderStage_Vertex;
const fragment_stage: u64 = c.WGPUShaderStage_Fragment;

test "an entry takes the one member in use and the defaults of Undefined" {
    var e: c.WGPUBindGroupLayoutEntry = .{ .binding = 3, .visibility = compute_stage };
    try testing.expect(entryFrom(&e) == .bad); // nothing set
    e.buffer.type = c.WGPUBufferBindingType_Undefined;
    try testing.expectEqual(Binding{ .buffer = .{ .kind = .uniform, .min_size = 0 } }, entryFrom(&e).ok.kind);
    e.buffer = .{ .type = c.WGPUBufferBindingType_ReadOnlyStorage, .minBindingSize = 16 };
    try testing.expectEqual(Binding{ .buffer = .{ .kind = .read_only_storage, .min_size = 16 } }, entryFrom(&e).ok.kind);
    e.buffer.type = c.WGPUBufferBindingType_Storage;
    try testing.expectEqual(BufferKind.storage, entryFrom(&e).ok.kind.buffer.kind);
    e.buffer.type = 99;
    try testing.expect(entryFrom(&e) == .bad);
    e.buffer = .{};
    e.sampler.type = c.WGPUSamplerBindingType_Undefined;
    try testing.expectEqual(Binding{ .sampler = .filtering }, entryFrom(&e).ok.kind);
    e.sampler.type = c.WGPUSamplerBindingType_NonFiltering;
    try testing.expectEqual(Binding{ .sampler = .non_filtering }, entryFrom(&e).ok.kind);
    e.sampler.type = c.WGPUSamplerBindingType_Comparison;
    try testing.expectEqual(Binding{ .sampler = .comparison }, entryFrom(&e).ok.kind);
    e.sampler.type = 99;
    try testing.expect(entryFrom(&e) == .bad);
    e.sampler = .{};
    e.texture = .{ .sampleType = c.WGPUTextureSampleType_Undefined, .viewDimension = c.WGPUTextureViewDimension_Undefined, .multisampled = 1 };
    try testing.expectEqual(Binding{ .texture = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = true } }, entryFrom(&e).ok.kind);
    e.texture.sampleType = c.WGPUTextureSampleType_Sint;
    e.texture.viewDimension = c.WGPUTextureViewDimension_CubeArray;
    try testing.expect(entryFrom(&e).ok.kind.texture.dimension == c.WGPUTextureViewDimension_CubeArray);
    e.texture.viewDimension = 99;
    try testing.expect(entryFrom(&e) == .bad);
    e.texture.viewDimension = c.WGPUTextureViewDimension_2D;
    e.texture.sampleType = 99;
    try testing.expect(entryFrom(&e) == .bad);
    e.texture = .{};
    e.storageTexture = .{ .access = c.WGPUStorageTextureAccess_Undefined, .format = c.WGPUTextureFormat_R32Float, .viewDimension = c.WGPUTextureViewDimension_Undefined };
    try testing.expectEqual(Binding{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } }, entryFrom(&e).ok.kind);
    e.storageTexture.access = c.WGPUStorageTextureAccess_ReadWrite;
    try testing.expect(entryFrom(&e).ok.kind.storage_texture.access == c.WGPUStorageTextureAccess_ReadWrite);
    e.storageTexture.viewDimension = 99;
    try testing.expect(entryFrom(&e) == .bad);
    e.storageTexture.viewDimension = c.WGPUTextureViewDimension_2D;
    e.storageTexture.format = c.WGPUTextureFormat_Undefined;
    try testing.expect(entryFrom(&e) == .bad);
    e.storageTexture.format = c.WGPUTextureFormat_R32Float;
    e.storageTexture.access = 99;
    try testing.expect(entryFrom(&e) == .bad);
}

test "an entry with two members, bad visibility, a dynamic offset or a binding array is refused" {
    var e: c.WGPUBindGroupLayoutEntry = .{ .binding = 0, .visibility = compute_stage, .buffer = .{ .type = c.WGPUBufferBindingType_Uniform }, .sampler = .{ .type = c.WGPUSamplerBindingType_Filtering } };
    try testing.expectEqualStrings("binding 0 must have exactly one of buffer, sampler, texture and storageTexture set, not 2", entryFrom(&e).bad.text());
    e.sampler = .{};
    e.visibility = 0x100;
    try testing.expect(std.mem.indexOf(u8, entryFrom(&e).bad.text(), "name no shader stage") != null);
    e.visibility = compute_stage;
    e.buffer.hasDynamicOffset = 1;
    try testing.expect(std.mem.indexOf(u8, entryFrom(&e).bad.text(), "dynamic offset") != null);
    e.buffer.hasDynamicOffset = 0;
    e.bindingArraySize = 4;
    try testing.expectEqualStrings("binding 0 is a binding array of buffers, but a binding array holds only single-sampled textures and samplers that do not compare", entryFrom(&e).bad.text());
    e.bindingArraySize = 1;
    try testing.expectEqual(@as(u32, 1), entryFrom(&e).ok.count);
}

test "a binding array holds single-sampled textures and samplers that do not compare, one binding per element" {
    var e: c.WGPUBindGroupLayoutEntry = .{ .binding = 2, .visibility = fragment_stage, .bindingArraySize = 16, .texture = .{ .sampleType = c.WGPUTextureSampleType_Float } };
    try testing.expectEqual(@as(u32, 16), entryFrom(&e).ok.count);
    e.texture.multisampled = 1;
    try testing.expect(std.mem.indexOf(u8, entryFrom(&e).bad.text(), "binding array of multisampled textures") != null);
    e.texture = .{};
    e.sampler.type = c.WGPUSamplerBindingType_NonFiltering;
    try testing.expectEqual(@as(u32, 16), entryFrom(&e).ok.count);
    e.sampler.type = c.WGPUSamplerBindingType_Comparison;
    try testing.expect(std.mem.indexOf(u8, entryFrom(&e).bad.text(), "binding array of comparison samplers") != null);
    e.sampler = .{};
    e.storageTexture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float };
    try testing.expect(std.mem.indexOf(u8, entryFrom(&e).bad.text(), "binding array of storage textures") != null);
    e.bindingArraySize = 0;
    try testing.expectEqual(@as(u32, 1), entryFrom(&e).ok.count);

    // Its elements' bindings are its own: no other entry may have one, and they count against the limits.
    const limits = limitsOf();
    var tex = [_]Entry{ .{ .binding = 0, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 4 }, uniform(4, compute_stage) };
    try testing.expect(layoutProblem(&tex, &limits) == null);
    try testing.expectEqual(Counts{ 1, 0, 4, 0, 0 }, countsOf(&tex));
    try testing.expectEqual(@as(usize, 5), slotCount(&tex));
    tex[1].binding = 3;
    try testing.expectEqualStrings("binding 3 is one of the binding array at binding 0, which takes bindings 0 to 3", layoutProblem(&tex, &limits).?.text());
    if (!errors.validation) return;
    const over = [_]Entry{.{ .binding = 990, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 11 }};
    try testing.expectEqualStrings("binding 1000 is not below maxBindingsPerBindGroup 1000", layoutProblem(&over, &limits).?.text());
    const many = [_]Entry{.{ .binding = 0, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 17 }};
    try testing.expectEqualStrings("17 samplers are visible to the compute stage, above maxSamplersPerShaderStage 16", layoutProblem(&many, &limits).?.text());
}

test "a binding belongs to its entry or to the binding array whose bindings it is among" {
    const entries = [_]Entry{ uniform(1, compute_stage), .{ .binding = 3, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 4 }, uniform(9, compute_stage) };
    try testing.expect(findElement(&entries, 0) == null);
    try testing.expectEqual(@as(usize, 0), findElement(&entries, 1).?.index);
    try testing.expect(findElement(&entries, 2) == null);
    for (3..7) |b| {
        const at = findElement(&entries, @intCast(b)).?;
        try testing.expectEqual(@as(usize, 1), at.index);
        try testing.expectEqual(@as(u32, @intCast(b - 3)), at.element);
    }
    try testing.expect(findElement(&entries, 7) == null);
    try testing.expectEqual(@as(usize, 2), findElement(&entries, 9).?.index);
    try testing.expect(findElement(&.{}, 0) == null);
}

test "a binding array needs the feature, and the shader's count must be the layout's" {
    const array = [_]Entry{.{ .binding = 0, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 2 }};
    try testing.expectEqualStrings("binding 0 is a binding array, which needs the feature binding_arrays, which the device was not created with", arrayFeatureProblem(&array, .empty).?.text());
    try testing.expect(arrayFeatureProblem(&array, .initOne(.binding_arrays)) == null);
    try testing.expect(arrayFeatureProblem(&.{uniform(0, compute_stage)}, .empty) == null);

    var r = resource(0, 0, .filtering_sampler);
    r.count = 2;
    try testing.expectEqual(@as(u32, 2), entryOfResource(&r, compute_stage).count);
    try testing.expect(countProblem(&.{&array}, &r) == null);
    r.count = 3;
    try testing.expectEqualStrings("binding 0 of group 0 has 3 elements in the shader and 2 in the bind group layout", countProblem(&.{&array}, &r).?.text());
    try testing.expectEqualStrings("binding 0 of group 0 has 1 elements in the shader and 2 in the bind group layout", countProblem(&.{&array}, &resource(0, 0, .filtering_sampler)).?.text());
    // what is not there is resourceProblem's
    try testing.expect(countProblem(&.{&array}, &resource(1, 0, .filtering_sampler)) == null);
    try testing.expect(countProblem(&.{&array}, &resource(0, 5, .filtering_sampler)) == null);

    // An auto layout takes the count; two stages must agree on it.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var other = r;
    other.count = 2;
    const clash = try deriveAuto(arena.allocator(), &.{ .{ .stage = compute_stage, .resources = &.{r} }, .{ .stage = fragment_stage, .resources = &.{other} } }, 4);
    try testing.expectEqualStrings("binding 0 of group 0 is a binding array of 3 in one stage and of 2 in another", clash.bad.text());
    const both = try deriveAuto(arena.allocator(), &.{ .{ .stage = compute_stage, .resources = &.{r} }, .{ .stage = fragment_stage, .resources = &.{r} } }, 4);
    try testing.expectEqual(@as(u32, 3), both.groups[0][0].count);
}

test "a binding array whose elements run past a u32, or past maxBindingsPerBindGroup, is refused in every build without overflowing" {
    const limits = limitsOf();
    // The elements' last binding is beyond u32: the message is built from wider numbers.
    const huge = [_]Entry{
        .{ .binding = 100, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 0xFFFF_FFF0 },
        uniform(101, compute_stage),
    };
    try testing.expectEqualStrings("binding 101 is one of the binding array at binding 100, which takes bindings 100 to 4294967379", layoutProblem(&huge, &limits).?.text());
    // Alone, it is above the device's bindings: the descriptor count the driver would be given is bounded in every build, as
    // are the counts of a stage.
    try testing.expectEqualStrings("binding 4294967379 is not below maxBindingsPerBindGroup 1000", layoutProblem(huge[0..1], &limits).?.text());
    const big = [_]Entry{.{ .binding = 0, .visibility = compute_stage, .kind = .{ .sampler = .filtering }, .count = 17 }};
    try testing.expectEqualStrings("17 samplers are visible to the compute stage, above maxSamplersPerShaderStage 16", layoutProblem(&big, &limits).?.text());
    const groups = [_][]const Entry{ &big, &big };
    try testing.expect(pipelineLayoutProblem(&groups, &limits) != null);
}

test "a layout is invalid with a repeated binding, a binding out of range, a vertex write or too many bindings of a stage" {
    const limits = limitsOf();
    try testing.expect(layoutProblem(&.{ uniform(0, compute_stage), uniform(1, compute_stage) }, &limits) == null);
    try testing.expect(layoutProblem(&.{}, &limits) == null);
    try testing.expectEqualStrings("binding 1 appears twice", layoutProblem(&.{ uniform(1, compute_stage), uniform(1, fragment_stage) }, &limits).?.text());
    if (!errors.validation) return;
    try testing.expect(std.mem.indexOf(u8, layoutProblem(&.{uniform(1000, compute_stage)}, &limits).?.text(), "not below maxBindingsPerBindGroup") != null);
    try testing.expect(std.mem.indexOf(u8, layoutProblem(&.{storage(0, vertex_stage, .storage)}, &limits).?.text(), "vertex stage") != null);
    try testing.expect(layoutProblem(&.{storage(0, vertex_stage, .read_only_storage)}, &limits) == null);
    const wt: Entry = .{ .binding = 0, .visibility = vertex_stage, .kind = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } } };
    try testing.expect(std.mem.indexOf(u8, layoutProblem(&.{wt}, &limits).?.text(), "writable storage texture") != null);
    var many: [13]Entry = undefined;
    for (&many, 0..) |*m, i| m.* = uniform(@intCast(i), compute_stage);
    try testing.expect(std.mem.indexOf(u8, layoutProblem(&many, &limits).?.text(), "13 uniform buffers are visible to the compute stage, above maxUniformBuffersPerShaderStage 12") != null);
    // the same bindings spread over stages are fine
    for (many[0..6]) |*m| m.visibility = vertex_stage;
    for (many[6..12]) |*m| m.visibility = fragment_stage;
    try testing.expect(layoutProblem(many[0..12], &limits) == null);
    var tiny = limits;
    tiny.maxBindingsPerBindGroup = 2;
    try testing.expect(std.mem.indexOf(u8, layoutProblem(&.{ uniform(0, compute_stage), uniform(1, compute_stage), uniform(2, compute_stage) }, &tiny).?.text(), "3 bindings are above maxBindingsPerBindGroup 2") != null);
}

test "a storage texture layout entry needs a format that can be a storage binding" {
    if (!errors.validation) return;
    const entry = struct {
        fn of(fmt: c.WGPUTextureFormat) Entry {
            return .{ .binding = 3, .visibility = compute_stage, .kind = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = fmt, .dimension = c.WGPUTextureViewDimension_2D } } };
        }
    }.of;
    const none = adapter_mod.FeatureSet.empty;
    try testing.expect(storageFormatProblem(&.{ uniform(0, compute_stage), entry(c.WGPUTextureFormat_R32Float), entry(c.WGPUTextureFormat_RGBA8Unorm) }, none) == null);
    try testing.expectEqualStrings("binding 3 is a r8unorm storage texture, which this device cannot use as one", storageFormatProblem(&.{entry(c.WGPUTextureFormat_R8Unorm)}, none).?.text());
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_BGRA8Unorm)}, none) != null);
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_BGRA8Unorm)}, adapter_mod.FeatureSet.initOne(.bgra8_unorm_storage)) == null);
    try testing.expect(storageFormatProblem(&.{ entry(c.WGPUTextureFormat_R8Unorm), entry(c.WGPUTextureFormat_RG11B10Ufloat) }, adapter_mod.FeatureSet.initOne(.texture_formats_tier1)) == null);
    try testing.expect(std.mem.indexOf(u8, storageFormatProblem(&.{entry(c.WGPUTextureFormat_Undefined)}, none).?.text(), "does not know") != null);
}

test "a storage texture's access must be one its format allows: read-write only r32, bgra8unorm write-only" {
    if (!errors.validation) return;
    const entry = struct {
        fn of(fmt: c.WGPUTextureFormat, access: c.WGPUStorageTextureAccess) Entry {
            return .{ .binding = 2, .visibility = compute_stage, .kind = .{ .storage_texture = .{ .access = access, .format = fmt, .dimension = c.WGPUTextureViewDimension_2D } } };
        }
    }.of;
    const none = adapter_mod.FeatureSet.empty;
    const bgra = adapter_mod.FeatureSet.initOne(.bgra8_unorm_storage);
    const ro = c.WGPUStorageTextureAccess_ReadOnly;
    const wo = c.WGPUStorageTextureAccess_WriteOnly;
    const rw = c.WGPUStorageTextureAccess_ReadWrite;
    for ([_]c.WGPUTextureFormat{ c.WGPUTextureFormat_R32Float, c.WGPUTextureFormat_R32Uint, c.WGPUTextureFormat_R32Sint }) |f| {
        for ([_]c.WGPUStorageTextureAccess{ ro, wo, rw }) |a| try testing.expect(storageFormatProblem(&.{entry(f, a)}, none) == null);
    }
    for ([_]c.WGPUTextureFormat{ c.WGPUTextureFormat_RGBA8Unorm, c.WGPUTextureFormat_RGBA8Uint, c.WGPUTextureFormat_RG32Float, c.WGPUTextureFormat_RGBA16Float, c.WGPUTextureFormat_RGBA32Float }) |f| {
        try testing.expect(storageFormatProblem(&.{entry(f, ro)}, none) == null);
        try testing.expect(storageFormatProblem(&.{entry(f, wo)}, none) == null);
        try testing.expect(storageFormatProblem(&.{entry(f, rw)}, none) != null);
    }
    try testing.expectEqualStrings("binding 2 is a rgba8unorm storage texture, which allows no read-write access", storageFormatProblem(&.{entry(c.WGPUTextureFormat_RGBA8Unorm, rw)}, none).?.text());
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_BGRA8Unorm, wo)}, bgra) == null);
    try testing.expectEqualStrings("binding 2 is a bgra8unorm storage texture, which allows only write-only access", storageFormatProblem(&.{entry(c.WGPUTextureFormat_BGRA8Unorm, ro)}, bgra).?.text());
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_BGRA8Unorm, rw)}, bgra) != null);
    // texture-formats-tier2 makes rgba8unorm read-write, and r8unorm (a tier1 storage format); tier1 alone does not
    const tier1 = adapter_mod.FeatureSet.initOne(.texture_formats_tier1);
    const tier2 = adapter_mod.FeatureSet.initMany(&.{ .texture_formats_tier1, .texture_formats_tier2 });
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_RGBA8Unorm, rw)}, tier1) != null);
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_RGBA8Unorm, rw)}, tier2) == null);
    try testing.expectEqualStrings("binding 2 is a r8unorm storage texture, which allows no read-write access", storageFormatProblem(&.{entry(c.WGPUTextureFormat_R8Unorm, rw)}, tier1).?.text());
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_R8Unorm, rw)}, tier2) == null);
    try testing.expect(storageFormatProblem(&.{entry(c.WGPUTextureFormat_RG8Unorm, rw)}, tier2) != null);
}

test "a pipeline layout sums the stage counts of its groups and has at most maxBindGroups groups" {
    const limits = limitsOf();
    var a: [7]Entry = undefined;
    for (&a, 0..) |*e, i| e.* = uniform(@intCast(i), compute_stage);
    const one: [1]Entry = .{uniform(0, compute_stage)};
    var six: [6]Entry = undefined;
    for (&six, 0..) |*e, i| e.* = uniform(@intCast(i), compute_stage);
    try testing.expect(pipelineLayoutProblem(&.{ &a, &one }, &limits) == null);
    if (errors.validation) try testing.expect(std.mem.indexOf(u8, pipelineLayoutProblem(&.{ &a, &six }, &limits).?.text(), "13 uniform buffers") != null);
    const groups: [5][]const Entry = @splat(&one);
    try testing.expect(std.mem.indexOf(u8, pipelineLayoutProblem(&groups, &limits).?.text(), "5 bind group layouts are above maxBindGroups 4") != null);
}

test "a filtering sampler may not sample an unfilterable-float texture, a non-filtering one may" {
    const make = struct {
        fn texture(binding: u32, sample_type: c.WGPUTextureSampleType) Entry {
            return .{ .binding = binding, .visibility = compute_stage, .kind = .{ .texture = .{ .sample_type = sample_type, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } } };
        }
        fn sampler(binding: u32, kind: SamplerKind) Entry {
            return .{ .binding = binding, .visibility = compute_stage, .kind = .{ .sampler = kind } };
        }
    };
    const pair: abi.WgzSamplePair = .{ .texture_group = 0, .texture_binding = 0, .sampler_group = 1, .sampler_binding = 3 };
    const unfilterable = [_]Entry{make.texture(0, c.WGPUTextureSampleType_UnfilterableFloat)};
    const float = [_]Entry{make.texture(0, c.WGPUTextureSampleType_Float)};
    const filtering = [_]Entry{make.sampler(3, .filtering)};
    const non_filtering = [_]Entry{make.sampler(3, .non_filtering)};
    try testing.expectEqualStrings(
        "the shader samples the unfilterable-float texture at binding 0 of group 0 with the filtering sampler at binding 3 of group 1",
        pairProblem(&.{ &unfilterable, &filtering }, pair).?.text(),
    );
    try testing.expect(pairProblem(&.{ &unfilterable, &non_filtering }, pair) == null);
    try testing.expect(pairProblem(&.{ &float, &filtering }, pair) == null);
    // Entries that are missing or of other kinds are `resourceProblem`'s.
    try testing.expect(pairProblem(&.{&unfilterable}, pair) == null);
    try testing.expect(pairProblem(&.{ &unfilterable, &.{} }, pair) == null);
    try testing.expect(pairProblem(&.{ &filtering, &filtering }, pair) == null);
    try testing.expect(pairProblem(&.{ &unfilterable, &unfilterable }, .{ .texture_group = 0, .texture_binding = 0, .sampler_group = 1, .sampler_binding = 0 }) == null);
}

test "layouts with equal entries are equivalent and find locates a binding" {
    const a = [_]Entry{ uniform(0, compute_stage), storage(2, compute_stage, .storage) };
    var b = a;
    try testing.expect(equivalent(&a, &b));
    b[1].visibility |= fragment_stage;
    try testing.expect(!equivalent(&a, &b));
    try testing.expect(!equivalent(&a, a[0..1]));
    try testing.expectEqual(@as(u32, 2), find(&a, 2).?.binding);
    try testing.expect(find(&a, 1) == null);
    try testing.expect(find(&.{}, 0) == null);
    var unsorted = [_]Entry{ uniform(5, 1), uniform(1, 1), uniform(3, 1) };
    sortEntries(&unsorted);
    try testing.expectEqual(@as(u32, 1), unsorted[0].binding);
    try testing.expectEqual(@as(u32, 5), unsorted[2].binding);
}

test "counts follow the binding kinds" {
    const entries = [_]Entry{
        uniform(0, 1),
        storage(1, 1, .storage),
        storage(2, 1, .read_only_storage),
        .{ .binding = 3, .visibility = 1, .kind = .{ .sampler = .filtering } },
        .{ .binding = 4, .visibility = 1, .kind = .{ .texture = .{ .sample_type = c.WGPUTextureSampleType_Float, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } } },
        .{ .binding = 5, .visibility = 1, .kind = .{ .storage_texture = .{ .access = c.WGPUStorageTextureAccess_WriteOnly, .format = c.WGPUTextureFormat_R32Float, .dimension = c.WGPUTextureViewDimension_2D } } },
    };
    try testing.expectEqual(Counts{ 1, 2, 1, 1, 1 }, countsOf(&entries));
}

test "an auto layout is the union of the stages' resources, with empty groups below the highest" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var buf = resource(2, 1, .storage_buffer);
    buf.min_binding_size = 16;
    var ro = resource(2, 0, .read_only_storage_buffer);
    ro.min_binding_size = 4;
    var tex = resource(2, 3, .sampled_texture);
    tex.sample_type = c.WGPUTextureSampleType_Float;
    tex.view_dimension = c.WGPUTextureViewDimension_2D;
    var st = resource(2, 4, .storage_texture);
    st.storage_format = c.WGPUTextureFormat_R32Float;
    st.storage_access = c.WGPUStorageTextureAccess_WriteOnly;
    st.view_dimension = c.WGPUTextureViewDimension_2D;
    const res = [_]abi.WgzResource{ buf, ro, tex, st, resource(2, 5, .filtering_sampler), resource(2, 6, .comparison_sampler), resource(2, 7, .uniform_buffer) };
    const d = (try deriveAuto(arena.allocator(), &.{.{ .stage = compute_stage, .resources = &res }}, 4)).groups;
    try testing.expectEqual(@as(usize, 3), d.len);
    try testing.expectEqual(@as(usize, 0), d[0].len);
    try testing.expectEqual(@as(usize, 0), d[1].len);
    try testing.expectEqual(@as(usize, 7), d[2].len);
    try testing.expectEqual(@as(u32, 0), d[2][0].binding); // sorted by binding
    try testing.expectEqual(Binding{ .buffer = .{ .kind = .read_only_storage, .min_size = 4 } }, d[2][0].kind);
    try testing.expectEqual(Binding{ .buffer = .{ .kind = .storage, .min_size = 16 } }, d[2][1].kind);
    try testing.expect(d[2][2].kind.texture.sample_type == c.WGPUTextureSampleType_Float);
    try testing.expect(d[2][3].kind.storage_texture.format == c.WGPUTextureFormat_R32Float);
    try testing.expectEqual(Binding{ .sampler = .filtering }, d[2][4].kind);
    try testing.expectEqual(Binding{ .sampler = .comparison }, d[2][5].kind);
    try testing.expectEqual(Binding{ .buffer = .{ .kind = .uniform, .min_size = 0 } }, d[2][6].kind);
    for (d[2]) |e| try testing.expectEqual(compute_stage, e.visibility);
}

test "an auto layout makes a binding visible to every stage that uses it and takes the larger minimum size" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var a = resource(0, 0, .uniform_buffer);
    a.min_binding_size = 16;
    var b = a;
    b.min_binding_size = 64;
    const only_f = resource(0, 1, .storage_buffer);
    const d = (try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{a} },
        .{ .stage = fragment_stage, .resources = &.{ b, only_f } },
    }, 4)).groups;
    try testing.expectEqual(@as(usize, 1), d.len);
    try testing.expectEqual(vertex_stage | fragment_stage, d[0][0].visibility);
    try testing.expectEqual(@as(u64, 64), d[0][0].kind.buffer.min_size);
    try testing.expectEqual(fragment_stage, d[0][1].visibility);
}

test "an auto layout with no resources has no groups, and conflicting stages or a group out of range are refused" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 0), (try deriveAuto(arena.allocator(), &.{.{ .stage = compute_stage, .resources = &.{} }}, 4)).groups.len);
    const clash = try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{resource(0, 0, .uniform_buffer)} },
        .{ .stage = fragment_stage, .resources = &.{resource(0, 0, .filtering_sampler)} },
    }, 4);
    try testing.expectEqualStrings("binding 0 of group 0 is used as different kinds of resource by the stages", clash.bad.text());
    const storage_clash = try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{resource(0, 0, .read_only_storage_buffer)} },
        .{ .stage = fragment_stage, .resources = &.{resource(0, 0, .storage_buffer)} },
    }, 4);
    try testing.expect(storage_clash == .bad);
    const far = try deriveAuto(arena.allocator(), &.{.{ .stage = compute_stage, .resources = &.{resource(4, 0, .uniform_buffer)} }}, 4);
    try testing.expectEqualStrings("group 4 is not below maxBindGroups 4", far.bad.text());
}

test "a resource needs its binding in the layout, visible to its stage, of the kind it declares" {
    var sized = resource(0, 0, .uniform_buffer);
    sized.min_binding_size = 32;
    var good = [_]Entry{uniform(0, compute_stage | fragment_stage)};
    const groups: []const []const Entry = &.{&good};
    try testing.expect(resourceProblem(groups, compute_stage, &sized) == null);
    try testing.expect(std.mem.indexOf(u8, resourceProblem(groups, compute_stage, &resource(1, 0, .uniform_buffer)).?.text(), "has 1 bind group layouts") != null);
    try testing.expect(std.mem.indexOf(u8, resourceProblem(groups, compute_stage, &resource(0, 7, .uniform_buffer)).?.text(), "does not have") != null);
    try testing.expect(std.mem.indexOf(u8, resourceProblem(groups, vertex_stage, &sized).?.text(), "not visible") != null);
    try testing.expect(std.mem.indexOf(u8, resourceProblem(groups, compute_stage, &resource(0, 0, .storage_buffer)).?.text(), "does not match") != null);
    // a minimum size in the layout must cover the shader's
    var small = [_]Entry{uniform(0, compute_stage)};
    small[0].kind.buffer.min_size = 16;
    try testing.expect(resourceProblem(&.{&small}, compute_stage, &sized) != null);
    small[0].kind.buffer.min_size = 32;
    try testing.expect(resourceProblem(&.{&small}, compute_stage, &sized) == null);
}

test "samplers, textures and storage textures are matched by their shader declaration" {
    const smp = [_]Entry{.{ .binding = 0, .visibility = fragment_stage, .kind = .{ .sampler = .non_filtering } }};
    try testing.expect(resourceProblem(&.{&smp}, fragment_stage, &resource(0, 0, .filtering_sampler)) == null);
    try testing.expect(resourceProblem(&.{&smp}, fragment_stage, &resource(0, 0, .comparison_sampler)) != null);
    const cmp = [_]Entry{.{ .binding = 0, .visibility = fragment_stage, .kind = .{ .sampler = .comparison } }};
    try testing.expect(resourceProblem(&.{&cmp}, fragment_stage, &resource(0, 0, .comparison_sampler)) == null);
    try testing.expect(resourceProblem(&.{&cmp}, fragment_stage, &resource(0, 0, .filtering_sampler)) != null);

    var tr = resource(0, 0, .sampled_texture);
    tr.sample_type = c.WGPUTextureSampleType_Float;
    tr.view_dimension = c.WGPUTextureViewDimension_2D;
    var tex = [_]Entry{.{ .binding = 0, .visibility = fragment_stage, .kind = .{ .texture = .{ .sample_type = c.WGPUTextureSampleType_UnfilterableFloat, .dimension = c.WGPUTextureViewDimension_2D, .multisampled = false } } }};
    try testing.expect(resourceProblem(&.{&tex}, fragment_stage, &tr) == null); // f32 sampling takes both float types
    tex[0].kind.texture.sample_type = c.WGPUTextureSampleType_Sint;
    try testing.expect(resourceProblem(&.{&tex}, fragment_stage, &tr) != null);
    tr.sample_type = c.WGPUTextureSampleType_Sint;
    try testing.expect(resourceProblem(&.{&tex}, fragment_stage, &tr) == null);
    tr.multisampled = 1;
    try testing.expect(resourceProblem(&.{&tex}, fragment_stage, &tr) != null);

    var sr = resource(0, 0, .storage_texture);
    sr.storage_format = c.WGPUTextureFormat_R32Float;
    sr.storage_access = c.WGPUStorageTextureAccess_WriteOnly;
    sr.view_dimension = c.WGPUTextureViewDimension_2D;
    var st = [_]Entry{entryOfResource(&sr, compute_stage)};
    try testing.expect(resourceProblem(&.{&st}, compute_stage, &sr) == null);
    st[0].kind.storage_texture.format = c.WGPUTextureFormat_R32Uint;
    try testing.expect(resourceProblem(&.{&st}, compute_stage, &sr) != null);
}

test "an f32 texture the shader only loads fits either float layout, and an auto layout merges the stages' float types" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var loaded = resource(0, 0, .sampled_texture);
    loaded.sample_type = c.WGPUTextureSampleType_UnfilterableFloat;
    loaded.view_dimension = c.WGPUTextureViewDimension_2D;
    var tex = [_]Entry{entryOfResource(&loaded, fragment_stage)};
    for ([_]c.WGPUTextureSampleType{ c.WGPUTextureSampleType_Float, c.WGPUTextureSampleType_UnfilterableFloat }) |have| {
        tex[0].kind.texture.sample_type = have;
        try testing.expect(resourceProblem(&.{&tex}, fragment_stage, &loaded) == null);
    }
    var sampled = loaded;
    sampled.sample_type = c.WGPUTextureSampleType_Float;
    // WebGPU's default layout: differing float types of one binding become `float`.
    const d = (try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{loaded} },
        .{ .stage = fragment_stage, .resources = &.{sampled} },
    }, 4)).groups;
    try testing.expect(d[0][0].kind.texture.sample_type == c.WGPUTextureSampleType_Float);
    try testing.expectEqual(vertex_stage | fragment_stage, d[0][0].visibility);
    const alone = (try deriveAuto(arena.allocator(), &.{.{ .stage = compute_stage, .resources = &.{loaded} }}, 4)).groups;
    try testing.expect(alone[0][0].kind.texture.sample_type == c.WGPUTextureSampleType_UnfilterableFloat);
    var sint = loaded;
    sint.sample_type = c.WGPUTextureSampleType_Sint;
    try testing.expect(try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{loaded} },
        .{ .stage = fragment_stage, .resources = &.{sint} },
    }, 4) == .bad);
}

test "an auto layout makes a storage texture written by one stage and read-written by another read-write, and refuses read-only with another access" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var w = resource(0, 0, .storage_texture);
    w.storage_format = c.WGPUTextureFormat_R32Float;
    w.storage_access = c.WGPUStorageTextureAccess_WriteOnly;
    w.view_dimension = c.WGPUTextureViewDimension_2D;
    var rw = w;
    rw.storage_access = c.WGPUStorageTextureAccess_ReadWrite;
    var ro = w;
    ro.storage_access = c.WGPUStorageTextureAccess_ReadOnly;
    for ([2][2]abi.WgzResource{ .{ w, rw }, .{ rw, w } }) |pair| {
        const d = (try deriveAuto(arena.allocator(), &.{
            .{ .stage = vertex_stage, .resources = &.{pair[0]} },
            .{ .stage = fragment_stage, .resources = &.{pair[1]} },
        }, 4)).groups;
        try testing.expect(d[0][0].kind.storage_texture.access == c.WGPUStorageTextureAccess_ReadWrite);
    }
    for ([_]abi.WgzResource{ w, rw }) |other| try testing.expect(try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{ro} },
        .{ .stage = fragment_stage, .resources = &.{other} },
    }, 4) == .bad);
    var other_format = w;
    other_format.storage_format = c.WGPUTextureFormat_R32Uint;
    try testing.expect(try deriveAuto(arena.allocator(), &.{
        .{ .stage = vertex_stage, .resources = &.{w} },
        .{ .stage = fragment_stage, .resources = &.{other_format} },
    }, 4) == .bad);
}
