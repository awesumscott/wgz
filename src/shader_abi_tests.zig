//! Tests of the shader ABI (`src/port/shader_abi.zig`, docs/design/spirv-emitter.md, "Reflection and ABI"): the extern layouts, the
//! webgpu.h names the reflection maps to, hand-written reflection expectations for wgz's own shaders and, in a `spirv` build, that
//! what the build step generated for every one of them is that reflection.
const std = @import("std");
const c = @import("c");
const abi = @import("shader_abi");
const wgz_shaders = @import("wgz_shaders");
const texts = @import("wgz_shader_texts");
const wgsl = @import("port/wgsl/wgsl.zig");

const reflect = wgsl.spirv.reflect;

test "the extern structs have the layout the port reads (64-bit)" {
    if (@sizeOf(usize) != 8) return error.SkipZigTest;
    // chain {next 8, sType 4 + 4 padding}, then version 16, count 20, pointer 24, requires count 32 (+ 4 padding), pointer 40.
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(c.WGPUChainedStruct));
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(abi.WgzShaderReflection));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(abi.WgzShaderReflection, "version"));
    try std.testing.expectEqual(@as(usize, 20), @offsetOf(abi.WgzShaderReflection, "entry_point_count"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(abi.WgzShaderReflection, "entry_points"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(abi.WgzShaderReflection, "requires_count"));
    try std.testing.expectEqual(@as(usize, 40), @offsetOf(abi.WgzShaderReflection, "requires"));
    try std.testing.expectEqual(@as(u32, 8), abi.abi_version);

    // name {ptr, len} 0..16, stage u64 16, workgroup_size 24..36, then five counts and pointers, then the immediates' size and
    // slots, the inter-stage built-ins, the clip distances and dual-source blending (+ 4 padding).
    try std.testing.expectEqual(@as(usize, 120), @sizeOf(abi.WgzEntryPoint));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(abi.WgzEntryPoint, "stage"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(abi.WgzEntryPoint, "workgroup_size"));
    try std.testing.expectEqual(@as(usize, 36), @offsetOf(abi.WgzEntryPoint, "resource_count"));
    try std.testing.expectEqual(@as(usize, 40), @offsetOf(abi.WgzEntryPoint, "resources"));
    try std.testing.expectEqual(@as(usize, 48), @offsetOf(abi.WgzEntryPoint, "input_count"));
    try std.testing.expectEqual(@as(usize, 56), @offsetOf(abi.WgzEntryPoint, "inputs"));
    try std.testing.expectEqual(@as(usize, 64), @offsetOf(abi.WgzEntryPoint, "output_count"));
    try std.testing.expectEqual(@as(usize, 72), @offsetOf(abi.WgzEntryPoint, "outputs"));
    try std.testing.expectEqual(@as(usize, 80), @offsetOf(abi.WgzEntryPoint, "pair_count"));
    try std.testing.expectEqual(@as(usize, 88), @offsetOf(abi.WgzEntryPoint, "pairs"));
    try std.testing.expectEqual(@as(usize, 96), @offsetOf(abi.WgzEntryPoint, "immediate_size"));
    try std.testing.expectEqual(@as(usize, 100), @offsetOf(abi.WgzEntryPoint, "immediate_slots"));
    try std.testing.expectEqual(@as(usize, 104), @offsetOf(abi.WgzEntryPoint, "inter_stage_builtins"));
    try std.testing.expectEqual(@as(usize, 108), @offsetOf(abi.WgzEntryPoint, "clip_distances"));
    try std.testing.expectEqual(@as(usize, 112), @offsetOf(abi.WgzEntryPoint, "dual_source_blending"));
    try std.testing.expectEqual(@as(usize, 16), @sizeOf(abi.WgzSamplePair));

    // group 0, binding 4, kind 8, min_binding_size u64 16, then seven u32 fields.
    try std.testing.expectEqual(@as(usize, 48), @sizeOf(abi.WgzResource));
    try std.testing.expectEqual(@as(usize, 8), @offsetOf(abi.WgzResource, "kind"));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(abi.WgzResource, "min_binding_size"));
    try std.testing.expectEqual(@as(usize, 24), @offsetOf(abi.WgzResource, "sample_type"));
    try std.testing.expectEqual(@as(usize, 28), @offsetOf(abi.WgzResource, "view_dimension"));
    try std.testing.expectEqual(@as(usize, 32), @offsetOf(abi.WgzResource, "multisampled"));
    try std.testing.expectEqual(@as(usize, 36), @offsetOf(abi.WgzResource, "storage_format"));
    try std.testing.expectEqual(@as(usize, 40), @offsetOf(abi.WgzResource, "storage_access"));
    try std.testing.expectEqual(@as(usize, 44), @offsetOf(abi.WgzResource, "count"));

    try std.testing.expectEqual(@as(usize, 20), @sizeOf(abi.WgzIo));
    try std.testing.expectEqual(@as(usize, 4), @alignOf(abi.WgzIo));
    try std.testing.expectEqual(@as(usize, 16), @offsetOf(abi.WgzIo, "sampling"));
}

test "the enums of the ABI have the values the port switches on" {
    try std.testing.expectEqual(@as(u32, 0), @backingInt(abi.ResourceKind.uniform_buffer));
    try std.testing.expectEqual(@as(u32, 2), @backingInt(abi.ResourceKind.read_only_storage_buffer));
    try std.testing.expectEqual(@as(u32, 6), @backingInt(abi.ResourceKind.storage_texture));
    try std.testing.expectEqual(@as(u32, 2), @backingInt(abi.Scalar.u32));
    try std.testing.expectEqual(@as(u32, 3), @backingInt(abi.Scalar.f16));
    try std.testing.expectEqual(@as(u32, 2), @backingInt(abi.Interpolation.flat));
    try std.testing.expectEqual(@as(u32, 4), @backingInt(abi.Sampling.either));
    try std.testing.expectEqual(@as(u32, 1 << 0), abi.InterStageBuiltin.front_facing.bit());
    try std.testing.expectEqual(@as(u32, 1 << 5), abi.InterStageBuiltin.subgroup_size.bit());
    // The build tool writes the front end's bits as they are.
    const names = comptime std.meta.fieldNames(abi.InterStageBuiltin);
    try std.testing.expectEqual(names.len, std.meta.fieldNames(reflect.InterStageBuiltin).len);
    inline for (names) |n| try std.testing.expectEqual(@field(abi.InterStageBuiltin, n).bit(), @field(reflect.InterStageBuiltin, n).bit());
    try std.testing.expectEqual(@as(c.WGPUSType, 0x7A47_0001), abi.s_type_reflection);
}

test "every WGPUFeatureName of webgpu.h is a web-tier Feature with its value" {
    const names = .{ "CoreFeaturesAndLimits", "DepthClipControl", "Depth32FloatStencil8", "TextureCompressionBC", "TextureCompressionBCSliced3D", "TextureCompressionETC2", "TextureCompressionASTC", "TextureCompressionASTCSliced3D", "TimestampQuery", "IndirectFirstInstance", "ShaderF16", "RG11B10UfloatRenderable", "BGRA8UnormStorage", "Float32Filterable", "Float32Blendable", "ClipDistances", "DualSourceBlending", "Subgroups", "TextureFormatsTier1", "TextureFormatsTier2", "PrimitiveIndex", "TextureComponentSwizzle" };
    inline for (names) |n| {
        const f = abi.Feature.fromValue(@field(c, "WGPUFeatureName_" ++ n)) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(abi.Feature.Tier.web, f.tier());
        try std.testing.expect(!f.wgz());
        try std.testing.expect(f.possible());
    }
    var webgpu: usize = 0;
    for (std.enums.values(abi.Feature)) |f| webgpu += @intFromBool(!f.wgz());
    try std.testing.expectEqual(names.len, webgpu);
}

test "wgz's own features are numbered from 0x7A47_1000 and only immediates is web tier" {
    try std.testing.expectEqual(@as(u32, 0x7A47_1000), abi.wgz_feature_base);
    try std.testing.expectEqual(abi.wgz_feature_base, @backingInt(abi.Feature.immediates));
    for (std.enums.values(abi.Feature)) |f| {
        if (!f.wgz()) continue;
        try std.testing.expect(@backingInt(f) >= abi.wgz_feature_base and @backingInt(f) < abi.wgz_feature_base + 0x1000);
        try std.testing.expectEqual(if (f == .immediates) abi.Feature.Tier.web else .native, f.tier());
    }
    try std.testing.expectEqual(abi.Feature.binding_arrays, abi.Feature.fromValue(@backingInt(abi.Feature.binding_arrays)).?);
    try std.testing.expectEqual(@as(?abi.Feature, null), abi.Feature.fromValue(abi.wgz_feature_base + 0xFFF));
    try std.testing.expectEqual(@as(?abi.Feature, null), abi.Feature.fromValue(0));
}

test "a feature is possible when this build's implementation can ever report it, and comptime-known" {
    const impl = @import("wgz_options").gpu_impl;
    for (std.enums.values(abi.Feature)) |f| {
        const want = !f.wgz() or switch (impl) {
            .port => true,
            .browser => f.tier() == .web,
            .wgpu_native => false,
        };
        try std.testing.expectEqual(want, f.possible());
    }
    comptime std.debug.assert(abi.Feature.timestamp_query.possible());
    comptime std.debug.assert(abi.Feature.binding_arrays.possible() == (impl == .port));
}

test "every device feature the front end's directives can need is a Feature of the same name" {
    inline for (comptime std.meta.fieldNames(wgsl.directives.Need)) |n| try std.testing.expect(@hasField(abi.Feature, n));
}

test "allPossible is comptime and false once one feature is impossible in this build" {
    comptime std.debug.assert(abi.allPossible(&.{}));
    comptime std.debug.assert(abi.allPossible(&.{ .shader_f16, .timestamp_query }));
    comptime std.debug.assert(abi.allPossible(&.{ .shader_f16, .binding_arrays }) == abi.Feature.binding_arrays.possible());
}

test "ShaderCode.unavailable has no payload, and a ShaderCode requires nothing unless told" {
    const u: abi.ShaderCode = .unavailable;
    try std.testing.expect(!u.available);
    try std.testing.expectEqual(@as(usize, 0), u.requires.count());
    switch (abi.format) {
        .wgsl => {
            try std.testing.expectEqual(@as(usize, 0), u.wgsl.len);
            const plain: abi.ShaderCode = .{ .wgsl = "fn f() {}" };
            try std.testing.expect(plain.available and plain.requires.count() == 0);
        },
        .spirv, .dxil, .spirv_dxil => {
            if (comptime abi.format.hasSpirv()) try std.testing.expectEqual(@as(usize, 0), u.spirv.len);
            if (comptime abi.format.hasDxil()) try std.testing.expectEqual(@as(usize, 0), u.dxil.len);
            try std.testing.expectEqual(@as(u32, 0), u.reflection.entry_point_count);
            try std.testing.expectEqual(@as(u32, 0), u.reflection.requires_count);
        },
    }
}

test "a FeatureSet holds any feature, webgpu.h's and wgz's" {
    var set: abi.FeatureSet = .empty;
    set.insert(.timestamp_query);
    set.insert(.binding_arrays);
    try std.testing.expect(set.contains(.binding_arrays) and set.contains(.timestamp_query) and !set.contains(.immediates));
    try std.testing.expectEqual(@as(usize, 2), set.count());
}

test "every texel format of the front end has a WGPUTextureFormat constant" {
    inline for (comptime reflect.textureFormatNames()) |name| {
        _ = @field(c, "WGPUTextureFormat_" ++ reflect.webgpuTextureFormat(name).?);
    }
}

/// The `WGPUTextureFormat` of the WGSL texel format `name`.
fn textureFormat(name: []const u8) c.WGPUTextureFormat {
    inline for (comptime reflect.textureFormatNames()) |n| {
        if (std.mem.eql(u8, n, name)) return @field(c, "WGPUTextureFormat_" ++ reflect.webgpuTextureFormat(n).?);
    }
    unreachable;
}

fn reflectionOf(arena: std.mem.Allocator, name: []const u8) !reflect.Reflection {
    const text = for (texts.all) |t| {
        if (std.mem.eql(u8, t.name, name)) break t.text;
    } else return error.TestUnexpectedResult;
    const result = try wgsl.compile(arena, .{ .path = name, .text = text });
    return (try wgsl.spirv.emit(arena, &result.module.?, .{})).reflection;
}

/// Whether the generated `got` says what the host reflection `want` says.
fn expectAbiMatches(want: reflect.Reflection, got: *const abi.WgzShaderReflection) !void {
    try std.testing.expectEqual(abi.s_type_reflection, got.chain.sType);
    try std.testing.expectEqual(@as(?*c.WGPUChainedStruct, null), got.chain.next);
    try std.testing.expectEqual(abi.abi_version, got.version);
    try std.testing.expectEqual(want.entry_points.len, got.entry_point_count);
    for (want.entry_points, got.entry_points[0..got.entry_point_count]) |w, g| {
        try std.testing.expectEqualStrings(w.name, g.name.data[0..g.name.length]);
        try std.testing.expectEqual(@as(c.WGPUShaderStage, switch (w.stage) {
            .vertex => c.WGPUShaderStage_Vertex,
            .fragment => c.WGPUShaderStage_Fragment,
            .compute => c.WGPUShaderStage_Compute,
        }), g.stage);
        try std.testing.expectEqual(w.workgroup_size, g.workgroup_size);
        try std.testing.expectEqual(w.resources.len, g.resource_count);
        for (w.resources, g.resources[0..g.resource_count]) |wr, gr| {
            try std.testing.expectEqual(wr.group, gr.group);
            try std.testing.expectEqual(wr.binding, gr.binding);
            try std.testing.expectEqualStrings(@tagName(wr.kind), @tagName(gr.kind));
            try std.testing.expectEqual(wr.min_binding_size, gr.min_binding_size);
            try std.testing.expectEqual(@as(c.WGPUTextureSampleType, switch (wr.sample_type) {
                .none => 0,
                .float => c.WGPUTextureSampleType_Float,
                .unfilterable_float => c.WGPUTextureSampleType_UnfilterableFloat,
                .sint => c.WGPUTextureSampleType_Sint,
                .uint => c.WGPUTextureSampleType_Uint,
            }), gr.sample_type);
            try std.testing.expectEqual(@as(c.WGPUTextureViewDimension, switch (wr.view_dimension) {
                .none => 0,
                .@"2d" => c.WGPUTextureViewDimension_2D,
            }), gr.view_dimension);
            try std.testing.expectEqual(@as(u32, @intFromBool(wr.multisampled)), gr.multisampled);
            try std.testing.expectEqual(if (wr.storage_format) |f| textureFormat(f) else 0, gr.storage_format);
            try std.testing.expectEqual(@as(c.WGPUStorageTextureAccess, switch (wr.storage_access) {
                .none => 0,
                .write_only => c.WGPUStorageTextureAccess_WriteOnly,
                .read_only => c.WGPUStorageTextureAccess_ReadOnly,
                .read_write => c.WGPUStorageTextureAccess_ReadWrite,
            }), gr.storage_access);
            try std.testing.expectEqual(wr.count, gr.count);
        }
        try std.testing.expectEqual(w.inter_stage_builtins, g.inter_stage_builtins);
        try expectIo(w.inputs, g.input_count, g.inputs);
        try expectIo(w.outputs, g.output_count, g.outputs);
        try std.testing.expectEqual(w.pairs.len, g.pair_count);
        for (w.pairs, g.pairs[0..g.pair_count]) |wp, gp| {
            try std.testing.expectEqual(wp.texture_group, gp.texture_group);
            try std.testing.expectEqual(wp.texture_binding, gp.texture_binding);
            try std.testing.expectEqual(wp.sampler_group, gp.sampler_group);
            try std.testing.expectEqual(wp.sampler_binding, gp.sampler_binding);
        }
    }
}

fn expectIo(want: []const reflect.Io, count: u32, got: [*]const abi.WgzIo) !void {
    try std.testing.expectEqual(want.len, count);
    for (want, got[0..count]) |w, g| {
        try std.testing.expectEqual(w.location, g.location);
        try std.testing.expectEqualStrings(@tagName(w.scalar), @tagName(g.scalar));
        try std.testing.expectEqual(w.components, g.components);
        try std.testing.expectEqualStrings(@tagName(w.interpolation), @tagName(g.interpolation));
        try std.testing.expectEqualStrings(@tagName(w.sampling), @tagName(g.sampling));
    }
}

test "the reflection of wgz's own shaders is what the shaders say" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // A read_write storage buffer: acid_compute doubles every word of one.
    const compute = (try reflectionOf(a, "acid_compute")).entry_points[0];
    try std.testing.expectEqualStrings("main", compute.name);
    try std.testing.expectEqual([3]u32{ 64, 1, 1 }, compute.workgroup_size);
    try std.testing.expectEqual(@as(usize, 1), compute.resources.len);
    try std.testing.expectEqual(reflect.ResourceKind.storage_buffer, compute.resources[0].kind);
    try std.testing.expectEqual(@as(u64, 4), compute.resources[0].min_binding_size);

    // A uniform buffer.
    const uniform = try reflectionOf(a, "uniform_color");
    const uniform_res = for (uniform.entry_points) |ep| {
        if (ep.resources.len != 0) break ep.resources;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 1), uniform_res.len);
    try std.testing.expectEqual(reflect.ResourceKind.uniform_buffer, uniform_res[0].kind);
    try std.testing.expectEqual(@as(u32, 0), uniform_res[0].group);
    try std.testing.expectEqual(@as(u32, 0), uniform_res[0].binding);

    // A sampled texture and a sampler, in binding order.
    const sample = try reflectionOf(a, "acid_sample");
    const fs = for (sample.entry_points) |ep| {
        if (ep.stage == .fragment) break ep;
    } else return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 2), fs.resources.len);
    try std.testing.expectEqual(reflect.ResourceKind.sampled_texture, fs.resources[0].kind);
    try std.testing.expectEqual(reflect.SampleType.float, fs.resources[0].sample_type);
    try std.testing.expectEqual(reflect.ViewDimension.@"2d", fs.resources[0].view_dimension);
    try std.testing.expectEqual(@as(u32, 0), fs.resources[0].binding);
    try std.testing.expectEqual(reflect.ResourceKind.filtering_sampler, fs.resources[1].kind);
    try std.testing.expectEqual(@as(u32, 1), fs.resources[1].binding);
    try std.testing.expectEqual(@as(usize, 1), fs.pairs.len);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 0, .sampler_group = 0, .sampler_binding = 1 }, fs.pairs[0]);

    // A storage texture, whose format is in the shader's text.
    const storage = (try reflectionOf(a, "storage_r32float")).entry_points[0];
    try std.testing.expectEqual(@as(usize, 1), storage.resources.len);
    try std.testing.expectEqual(reflect.ResourceKind.storage_texture, storage.resources[0].kind);
    try std.testing.expectEqualStrings("r32float", storage.resources[0].storage_format.?);
    try std.testing.expectEqual(reflect.StorageAccess.write_only, storage.resources[0].storage_access);
}

test "in a build with SPIR-V the generated module of every wgz shader holds its words, its reflection and any DXIL per entry point" {
    if (comptime !abi.format.hasSpirv()) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var seen: usize = 0;
    inline for (comptime shaderNames()) |name| {
        const code: abi.ShaderCode = @field(wgz_shaders, name);
        // A shader whose requirements this build cannot have (immediates on wgpu-native) holds nothing.
        if (comptime !code.available) {
            try std.testing.expectEqual(@as(usize, 0), code.spirv.len);
            seen += 1;
            continue;
        }
        try std.testing.expectEqual(@as(u32, 0x07230203), code.spirv[0]);
        try std.testing.expectEqual(@as(u32, 0x00010300), code.spirv[1]);
        try expectAbiMatches(try reflectionOf(arena.allocator(), name), code.reflection);
        if (comptime abi.format.hasDxil()) try std.testing.expectEqual(@as(usize, code.reflection.entry_point_count), code.dxil.len);
        seen += 1;
    }
    try std.testing.expectEqual(texts.all.len, seen);
}

test "a wgz test build with SPIR-V carries each wgz shader's Vulkan 1.1 words where they differ: beside its words on the port, as them on wgpu-native" {
    // wgz's own test builds force the port's 1.1 path, so a port build carries the words whatever the target; naga takes only those.
    // A dependent's test build does not (`tests/shader_consumer`).
    try std.testing.expect(abi.own_test_build);
    try std.testing.expectEqual(abi.format.hasSpirv(), abi.spirv_1_1 or abi.spirv_is_1_1);
    try std.testing.expect(!(abi.spirv_1_1 and abi.spirv_is_1_1));
    if (comptime !abi.format.hasSpirv()) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var carried: usize = 0;
    inline for (comptime shaderNames()) |name| {
        const code: abi.ShaderCode = @field(wgz_shaders, name);
        // A shader whose requirements this build cannot have (immediates on wgpu-native) holds no words at all.
        if (comptime !code.available) continue;
        const text = for (texts.all) |t| {
            if (std.mem.eql(u8, t.name, name)) break t.text;
        } else unreachable;
        const module = (try wgsl.compile(a, .{ .path = name, .text = text })).module.?;
        // A test build generates its words with debug names.
        const v11 = try wgsl.spirv.emit(a, &module, .{ .vulkan_1_1 = true });
        const v13 = try wgsl.spirv.emit(a, &module, .{});
        if (std.mem.eql(u32, v11.words, v13.words)) {
            try std.testing.expectEqualSlices(u32, v13.words, code.spirv);
            try std.testing.expectEqual(@as(usize, 0), code.spirv_1_1.len);
        } else {
            try std.testing.expectEqualSlices(u32, if (abi.spirv_is_1_1) v11.words else v13.words, code.spirv);
            try std.testing.expectEqualSlices(u32, if (abi.spirv_1_1) v11.words else &.{}, code.spirv_1_1);
            carried += 1;
        }
    }
    // `acid_load` loads texels, which the 1.1 words clamp.
    try std.testing.expect(carried > 0);
}

fn shaderNames() [texts.all.len][]const u8 {
    var out: [texts.all.len][]const u8 = undefined;
    for (texts.all, &out) |t, *o| o.* = t.name;
    return out;
}
