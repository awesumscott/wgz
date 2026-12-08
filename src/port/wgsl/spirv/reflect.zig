//! Reflection of a module's entry points (docs/design/spirv-emitter.md, "Reflection and ABI"): what a pipeline needs to know that
//! the SPIR-V words do not say outright, built from the IR as host data. The build tool (`src/build/wgsl_compile.zig`) writes it out as
//! Zig source in the shape of `src/port/shader_abi.zig`'s extern structs, whose enumerants this file's names map to one to one.
const std = @import("std");
const ir = @import("../ir.zig");
const types = @import("../types.zig");
const interface = @import("../interface.zig");
const directives = @import("../directives.zig");

/// What a bound resource is.
pub const ResourceKind = enum { uniform_buffer, storage_buffer, read_only_storage_buffer, filtering_sampler, comparison_sampler, sampled_texture, storage_texture };

/// The sample type of a sampled texture; `none` for everything else. An f32 texture is `float` when its entry point passes it to a
/// texture builtin that also takes a sampler, and `unfilterable_float` otherwise, as WebGPU's default pipeline layout derives it.
pub const SampleType = enum { none, float, unfilterable_float, sint, uint };

/// The view dimension of a texture; `none` for everything else. The front end has 2D textures only.
pub const ViewDimension = enum { none, @"2d" };

/// The access of a storage texture; `none` for everything else.
pub const StorageAccess = enum { none, write_only, read_only, read_write };

/// The scalar type of a location.
pub const Scalar = enum { f32, i32, u32, f16 };

/// How a location is interpolated.
pub const Interpolation = enum { perspective, linear, flat };

/// Where within the pixel a location is sampled.
pub const Sampling = enum { center, centroid, sample, first, either };

/// WebGPU's Inter-Stage Builtins, in the order of `shader_abi.InterStageBuiltin`: the fragment inputs that each take one of
/// `maxInterStageShaderVariables`. The front end has the first three; the others come with their extensions.
pub const InterStageBuiltin = enum(u5) {
    front_facing,
    sample_index,
    sample_mask,
    primitive_index,
    subgroup_invocation_id,
    subgroup_size,

    /// The built-in's bit in `EntryPoint.inter_stage_builtins`.
    pub fn bit(b: InterStageBuiltin) u32 {
        return @as(u32, 1) << @backingInt(b);
    }
};

/// One resource an entry point statically uses. Fields that do not apply to its kind keep their defaults (zero in the ABI).
pub const Resource = struct {
    group: u32,
    binding: u32,
    kind: ResourceKind,
    /// The store type's size; for a runtime-sized array, with one element. Buffers only.
    min_binding_size: u64 = 0,
    sample_type: SampleType = .none,
    view_dimension: ViewDimension = .none,
    multisampled: bool = false,
    /// A storage texture's WGSL texel format name (`rgba8unorm`); `webgpuTextureFormat` names its `WGPUTextureFormat`.
    storage_format: ?[]const u8 = null,
    storage_access: StorageAccess = .none,
    /// The elements of a binding array, which take the bindings from `binding` on; 1 for everything else.
    count: u32 = 1,
};

/// One user location of an entry point's inputs or outputs (built-ins are not listed).
pub const Io = struct {
    location: u32,
    scalar: Scalar,
    /// 1 for a scalar, else the vector's width.
    components: u32,
    interpolation: Interpolation,
    sampling: Sampling,
};

/// A texture and a sampler an entry point passes to one sampling builtin, as the (group, binding) of each.
pub const SamplePair = struct {
    texture_group: u32,
    texture_binding: u32,
    sampler_group: u32,
    sampler_binding: u32,
};

/// One entry point.
pub const EntryPoint = struct {
    name: []const u8,
    stage: interface.Stage,
    /// All zeros except for compute.
    workgroup_size: [3]u32,
    resources: []const Resource,
    inputs: []const Io,
    outputs: []const Io,
    /// Every texture and sampler the entry point samples together, through calls and parameters, each pair once, in order of first use.
    pairs: []const SamplePair = &.{},
    /// The size of the `immediate` variable it uses, rounded up to 4 bytes; 0 without one.
    immediate_size: u32 = 0,
    /// Bit `i` is set when 4-byte slot `i` of that variable holds data (WGSL's `AccessibleSlots`), which a draw or dispatch needs set.
    immediate_slots: u32 = 0,
    /// The inter-stage built-ins among its inputs (`InterStageBuiltin.bit`).
    inter_stage_builtins: u32 = 0,
    /// The size of the `clip_distances` array a vertex shader writes; 0 without one.
    clip_distances: u32 = 0,
    /// Whether a fragment shader's outputs are the two sources of dual-source blending (`@blend_src`).
    dual_source_blending: bool = false,
};

/// The reflection of a module: its entry points in source order, and the device features its directives need.
pub const Reflection = struct {
    entry_points: []const EntryPoint = &.{},
    requires: directives.Needs = .empty,
};

/// The `WGPUTextureFormat` suffix (`R32Float` for `WGPUTextureFormat_R32Float`) of each WGSL texel format name.
const texture_formats = std.StaticStringMap([]const u8).initComptime(.{
    .{ "rgba8unorm", "RGBA8Unorm" },
    .{ "rgba8snorm", "RGBA8Snorm" },
    .{ "rgba8uint", "RGBA8Uint" },
    .{ "rgba8sint", "RGBA8Sint" },
    .{ "bgra8unorm", "BGRA8Unorm" },
    .{ "rgba16unorm", "RGBA16Unorm" },
    .{ "rgba16snorm", "RGBA16Snorm" },
    .{ "rgba16uint", "RGBA16Uint" },
    .{ "rgba16sint", "RGBA16Sint" },
    .{ "rgba16float", "RGBA16Float" },
    .{ "rgba32uint", "RGBA32Uint" },
    .{ "rgba32sint", "RGBA32Sint" },
    .{ "rgba32float", "RGBA32Float" },
    .{ "rgb10a2uint", "RGB10A2Uint" },
    .{ "rgb10a2unorm", "RGB10A2Unorm" },
    .{ "rg11b10ufloat", "RG11B10Ufloat" },
    .{ "r8unorm", "R8Unorm" },
    .{ "r8snorm", "R8Snorm" },
    .{ "r8uint", "R8Uint" },
    .{ "r8sint", "R8Sint" },
    .{ "r16unorm", "R16Unorm" },
    .{ "r16snorm", "R16Snorm" },
    .{ "r16uint", "R16Uint" },
    .{ "r16sint", "R16Sint" },
    .{ "r16float", "R16Float" },
    .{ "r32uint", "R32Uint" },
    .{ "r32sint", "R32Sint" },
    .{ "r32float", "R32Float" },
    .{ "rg8unorm", "RG8Unorm" },
    .{ "rg8snorm", "RG8Snorm" },
    .{ "rg8uint", "RG8Uint" },
    .{ "rg8sint", "RG8Sint" },
    .{ "rg16unorm", "RG16Unorm" },
    .{ "rg16snorm", "RG16Snorm" },
    .{ "rg16uint", "RG16Uint" },
    .{ "rg16sint", "RG16Sint" },
    .{ "rg16float", "RG16Float" },
    .{ "rg32uint", "RG32Uint" },
    .{ "rg32sint", "RG32Sint" },
    .{ "rg32float", "RG32Float" },
});

/// The `WGPUTextureFormat` suffix of the WGSL texel format `wgsl_name`; null for a name that is no texel format.
pub fn webgpuTextureFormat(wgsl_name: []const u8) ?[]const u8 {
    return texture_formats.get(wgsl_name);
}

/// The WGSL texel format names `webgpuTextureFormat` knows.
pub fn textureFormatNames() []const []const u8 {
    return texture_formats.keys();
}

fn scalarOf(pool: *const types.Pool, t: types.TypeId) Scalar {
    return switch (pool.scalarOf(t).?) {
        .i32 => .i32,
        .u32 => .u32,
        .f16 => .f16,
        else => .f32,
    };
}

fn componentsOf(pool: *const types.Pool, t: types.TypeId) u32 {
    return switch (pool.get(t)) {
        .vec => |v| v.n,
        else => 1,
    };
}

fn ioOf(pool: *const types.Pool, io: ir.Io) ?Io {
    const loc = switch (io.kind) {
        .location => |l| l,
        .builtin => return null,
    };
    return .{
        .location = loc.n,
        .scalar = scalarOf(pool, io.type),
        .components = componentsOf(pool, io.type),
        .interpolation = switch (loc.interpolation.type) {
            .perspective => .perspective,
            .linear => .linear,
            .flat => .flat,
        },
        .sampling = switch (loc.interpolation.sampling) {
            .center => .center,
            .centroid => .centroid,
            .sample => .sample,
            .first => .first,
            .either => .either,
        },
    };
}

/// The inter-stage built-ins among `inputs`, as `InterStageBuiltin` bits.
fn interStageBuiltins(inputs: []const ir.Io) u32 {
    var bits: u32 = 0;
    for (inputs) |io| switch (io.kind) {
        .builtin => |b| bits |= switch (b) {
            .front_facing => InterStageBuiltin.front_facing.bit(),
            .sample_index => InterStageBuiltin.sample_index.bit(),
            .sample_mask => InterStageBuiltin.sample_mask.bit(),
            .subgroup_invocation_id => InterStageBuiltin.subgroup_invocation_id.bit(),
            .subgroup_size => InterStageBuiltin.subgroup_size.bit(),
            else => 0,
        },
        .location => {},
    };
    return bits;
}

/// The size of the `clip_distances` array among `outputs`, or 0.
fn clipDistances(pool: *const types.Pool, outputs: []const ir.Io) u32 {
    for (outputs) |io| {
        if (io.kind == .builtin and io.kind.builtin == .clip_distances) return interface.clipDistanceCount(pool, io.type).?;
    }
    return 0;
}

fn ioList(arena: std.mem.Allocator, pool: *const types.Pool, list: []const ir.Io) std.mem.Allocator.Error![]const Io {
    var out: std.ArrayList(Io) = .empty;
    for (list) |io| if (ioOf(pool, io)) |r| try out.append(arena, r);
    return out.items;
}

fn resourceOf(pool: *const types.Pool, g: ir.Global, sampled: bool) Resource {
    const b = g.binding.?;
    var r: Resource = .{ .group = b.group, .binding = b.binding, .kind = .filtering_sampler };
    // A binding array is reflected as its element, with its count.
    const ty = switch (pool.get(g.type)) {
        .binding_array => |a| blk: {
            r.count = a.count;
            break :blk a.elem;
        },
        else => g.type,
    };
    switch (pool.get(ty)) {
        .texture_sampled => |elem| {
            r.kind = .sampled_texture;
            r.sample_type = switch (scalarOf(pool, elem)) {
                .i32 => .sint,
                .u32 => .uint,
                else => if (sampled) .float else .unfilterable_float, // f32: a texture of f16 is no WGSL type
            };
            r.view_dimension = .@"2d";
        },
        .texture_storage => |s| {
            r.kind = .storage_texture;
            r.view_dimension = .@"2d";
            r.storage_format = s.format.entry().name;
            r.storage_access = switch (s.access) {
                .write => .write_only,
                .read => .read_only,
                .read_write => .read_write,
            };
        },
        .sampler => {},
        else => {
            r.kind = if (g.space == .uniform) .uniform_buffer else if (g.access == .read) .read_only_storage_buffer else .storage_buffer;
            r.min_binding_size = pool.sizeOf(ty);
        },
    }
    return r;
}

/// Where a texture value of function `f` comes from: a global (loaded, or an element of a binding array loaded) or a parameter.
const Origin = union(enum) { global: ir.GlobalId, param: u32, other };

fn originOf(f: *const ir.Function, i: ir.InstId) Origin {
    return switch (f.insts[i].op) {
        .param => |n| .{ .param = n },
        .load => |p| globalOf(f, p),
        else => .other,
    };
}

/// The global pointer `p` points into: the global's own, or one of its elements.
fn globalOf(f: *const ir.Function, p: ir.InstId) Origin {
    return switch (f.insts[p].op) {
        .global_ptr => |g| .{ .global = g },
        .access => |a| globalOf(f, a.base),
        .access_const => |a| globalOf(f, a.base),
        else => .other,
    };
}

/// What function `f` and its callees sample: the globals, the parameters whose argument is sampled, and the texture and sampler
/// pairs, each side a global or a parameter of `f`.
const Sampled = struct {
    globals: []bool,
    params: []bool,
    pairs: *std.ArrayList(Pair),
};

const Pair = struct { texture: Origin, sampler: Origin };

fn originEql(a: Origin, b: Origin) bool {
    return switch (a) {
        .global => |g| b == .global and b.global == g,
        .param => |n| b == .param and b.param == n,
        .other => false,
    };
}

fn addPair(arena: std.mem.Allocator, out: Sampled, pair: Pair) std.mem.Allocator.Error!void {
    if (pair.texture == .other or pair.sampler == .other) return;
    for (out.pairs.items) |p| if (originEql(p.texture, pair.texture) and originEql(p.sampler, pair.sampler)) return;
    try out.pairs.append(arena, pair);
}

fn markSampled(f: *const ir.Function, out: Sampled, i: ir.InstId) void {
    switch (originOf(f, i)) {
        .global => |g| out.globals[g] = true,
        .param => |n| out.params[n] = true,
        .other => {},
    }
}

/// For every function, the textures it passes to a sample with a sampler, directly or through the functions it calls, and which
/// sampler each one met.
fn sampledTextures(arena: std.mem.Allocator, module: *const ir.Module) std.mem.Allocator.Error![]const Sampled {
    const all = try arena.alloc(Sampled, module.functions.len);
    // Callees have smaller ids than their callers, so in increasing order every callee is done before its callers.
    for (module.functions, all) |*f, *out| {
        const pairs = try arena.create(std.ArrayList(Pair));
        pairs.* = .empty;
        out.* = .{ .globals = try arena.alloc(bool, module.globals.len), .params = try arena.alloc(bool, f.params.len), .pairs = pairs };
        @memset(out.globals, false);
        @memset(out.params, false);
        for (f.insts) |in| switch (in.op) {
            .sample => |smp| {
                markSampled(f, out.*, smp.texture);
                try addPair(arena, out.*, .{ .texture = originOf(f, smp.texture), .sampler = originOf(f, smp.sampler) });
            },
            .call => |c| {
                const callee = all[c.func];
                for (out.globals, callee.globals) |*g, used| g.* = g.* or used;
                for (c.args, callee.params) |arg, used| if (used) markSampled(f, out.*, arg);
                for (callee.pairs.items) |p| {
                    const texture = switch (p.texture) {
                        .param => |n| originOf(f, c.args[n]),
                        else => p.texture,
                    };
                    const sampler = switch (p.sampler) {
                        .param => |n| originOf(f, c.args[n]),
                        else => p.sampler,
                    };
                    try addPair(arena, out.*, .{ .texture = texture, .sampler = sampler });
                }
            },
            else => {},
        };
    }
    return all;
}

fn pairsOf(arena: std.mem.Allocator, module: *const ir.Module, found: []const Pair) std.mem.Allocator.Error![]const SamplePair {
    var out: std.ArrayList(SamplePair) = .empty;
    for (found) |p| {
        if (p.texture != .global or p.sampler != .global) continue;
        const t = module.globals[p.texture.global].binding.?;
        const s = module.globals[p.sampler.global].binding.?;
        try out.append(arena, .{ .texture_group = t.group, .texture_binding = t.binding, .sampler_group = s.group, .sampler_binding = s.binding });
    }
    return out.items;
}

/// The reflection of `module`'s entry points. Everything is allocated in `arena`.
/// WGSL's `AccessibleSlots` of type `t` placed at byte `offset`, as a mask of 4-byte slots: every slot that holds a byte of a
/// scalar, vector component, matrix column or struct member, and none of the padding. `t` is host-shareable and holds no array
/// (the `immediate` address space allows none), so it is at most 64 bytes.
fn accessibleSlots(pool: *const types.Pool, t: types.TypeId, offset: u64) u32 {
    switch (pool.get(t)) {
        .mat => |m| {
            // A column is a vector of `rows`; its stride is its size rounded up to its alignment (vec3's is vec4's).
            const column = m.rows * pool.sizeOf(m.elem);
            const stride = if (m.rows == 3) column + pool.sizeOf(m.elem) else column;
            var mask: u32 = 0;
            for (0..m.cols) |i| mask |= slotsOfBytes(offset + i * stride, column);
            return mask;
        },
        .@"struct" => {
            var mask: u32 = 0;
            for (pool.structInfo(t).members) |m| mask |= accessibleSlots(pool, m.type, offset + m.offset);
            return mask;
        },
        else => return slotsOfBytes(offset, pool.sizeOf(t)),
    }
}

/// The 4-byte slots that bytes `[offset, offset + size)` touch, as a mask.
fn slotsOfBytes(offset: u64, size: u64) u32 {
    var mask: u32 = 0;
    for (offset / 4..(offset + size - 1) / 4 + 1) |i| mask |= @as(u32, 1) << @intCast(i);
    return mask;
}

pub fn reflect(arena: std.mem.Allocator, module: *const ir.Module) std.mem.Allocator.Error!Reflection {
    const eps = try arena.alloc(EntryPoint, module.entry_points.len);
    const sampled = try sampledTextures(arena, module);
    for (module.entry_points, eps) |ep, *out| {
        const resources = try arena.alloc(Resource, ep.resources.len);
        for (ep.resources, resources) |id, *r| r.* = resourceOf(&module.types, module.globals[id], sampled[ep.function].globals[id]);
        out.* = .{
            .name = ep.name,
            .stage = ep.stage,
            .workgroup_size = ep.workgroup_size orelse .{ 0, 0, 0 },
            .resources = resources,
            .inputs = try ioList(arena, &module.types, ep.inputs),
            .outputs = try ioList(arena, &module.types, ep.outputs),
            .pairs = try pairsOf(arena, module, sampled[ep.function].pairs.items),
            .inter_stage_builtins = if (ep.stage == .fragment) interStageBuiltins(ep.inputs) else 0,
            .clip_distances = clipDistances(&module.types, ep.outputs),
            .dual_source_blending = for (ep.outputs) |io| {
                if (io.kind == .location and io.kind.location.blend_src != null) break true;
            } else false,
        };
        if (ep.immediate) |g| {
            const ty = module.globals[g].type;
            out.immediate_size = @intCast(types.roundUp(4, module.types.sizeOf(ty)));
            out.immediate_slots = accessibleSlots(&module.types, ty, 0);
        }
    }
    return .{ .entry_points = eps, .requires = module.requires };
}
