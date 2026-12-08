//! Unit tests of the reflection (docs/design/spirv-emitter.md, "Reflection and ABI"): hand-written expectations for each kind of
//! resource and for the entry point interface.
const std = @import("std");
const wgsl = @import("../wgsl.zig");
const spirv = @import("spirv.zig");
const reflect = spirv.reflect;
const resolve = @import("../resolve.zig");

fn reflectText(arena: std.mem.Allocator, text: []const u8) !reflect.Reflection {
    const result = try wgsl.compile(arena, .{ .path = "t.wgsl", .text = text });
    const module = result.module orelse return error.TestUnexpectedResult;
    return (try spirv.emit(arena, &module, .{})).reflection;
}

test "every kind of resource is reflected with its group, binding and type" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\struct U { a: vec4f, b: f32 }
        \\@group(0) @binding(0) var<uniform> u: U;
        \\@group(0) @binding(1) var<storage, read> ro: array<u32>;
        \\@group(0) @binding(2) var<storage, read_write> rw: array<vec4f, 3>;
        \\@group(1) @binding(0) var tf: texture_2d<f32>;
        \\@group(1) @binding(1) var ti: texture_2d<i32>;
        \\@group(1) @binding(2) var tu: texture_2d<u32>;
        \\@group(1) @binding(3) var s: sampler;
        \\@group(2) @binding(0) var sw: texture_storage_2d<rgba8unorm, write>;
        \\@group(2) @binding(1) var sr: texture_storage_2d<r32uint, read>;
        \\@group(2) @binding(2) var srw: texture_storage_2d<r32float, read_write>;
        \\@compute @workgroup_size(4, 2) fn main() {
        \\  let a = u.b + f32(ro[0]) + rw[0].x;
        \\  let c = textureLoad(tf, vec2i(0), 0) + vec4f(textureLoad(ti, vec2i(0), 0)) + vec4f(textureLoad(tu, vec2i(0), 0));
        \\  let d = textureSampleLevel(tf, s, vec2f(0.0), 0.0);
        \\  textureStore(sw, vec2i(0), vec4f(a) + c + d);
        \\  let e = textureLoad(sr, vec2i(0));
        \\  textureStore(srw, vec2i(0), vec4f(textureLoad(srw, vec2i(0)).x + f32(e.x)));
        \\}
    );
    try std.testing.expectEqual(@as(usize, 1), r.entry_points.len);
    const ep = r.entry_points[0];
    try std.testing.expectEqualStrings("main", ep.name);
    try std.testing.expectEqual(wgsl.interface.Stage.compute, ep.stage);
    try std.testing.expectEqual([3]u32{ 4, 2, 1 }, ep.workgroup_size);
    try std.testing.expectEqual(@as(usize, 0), ep.inputs.len);
    try std.testing.expectEqual(@as(usize, 0), ep.outputs.len);
    const want = [_]reflect.Resource{
        .{ .group = 0, .binding = 0, .kind = .uniform_buffer, .min_binding_size = 32 },
        .{ .group = 0, .binding = 1, .kind = .read_only_storage_buffer, .min_binding_size = 4 },
        .{ .group = 0, .binding = 2, .kind = .storage_buffer, .min_binding_size = 48 },
        .{ .group = 1, .binding = 0, .kind = .sampled_texture, .sample_type = .float, .view_dimension = .@"2d" },
        .{ .group = 1, .binding = 1, .kind = .sampled_texture, .sample_type = .sint, .view_dimension = .@"2d" },
        .{ .group = 1, .binding = 2, .kind = .sampled_texture, .sample_type = .uint, .view_dimension = .@"2d" },
        .{ .group = 1, .binding = 3, .kind = .filtering_sampler },
        .{ .group = 2, .binding = 0, .kind = .storage_texture, .view_dimension = .@"2d", .storage_format = "rgba8unorm", .storage_access = .write_only },
        .{ .group = 2, .binding = 1, .kind = .storage_texture, .view_dimension = .@"2d", .storage_format = "r32uint", .storage_access = .read_only },
        .{ .group = 2, .binding = 2, .kind = .storage_texture, .view_dimension = .@"2d", .storage_format = "r32float", .storage_access = .read_write },
    };
    try std.testing.expectEqual(want.len, ep.resources.len);
    for (want, ep.resources) |w, got| {
        try std.testing.expectEqual(w.group, got.group);
        try std.testing.expectEqual(w.binding, got.binding);
        try std.testing.expectEqual(w.kind, got.kind);
        try std.testing.expectEqual(w.min_binding_size, got.min_binding_size);
        try std.testing.expectEqual(w.sample_type, got.sample_type);
        try std.testing.expectEqual(w.view_dimension, got.view_dimension);
        try std.testing.expectEqual(w.multisampled, got.multisampled);
        try std.testing.expectEqual(w.storage_access, got.storage_access);
        if (w.storage_format) |f| try std.testing.expectEqualStrings(f, got.storage_format.?) else try std.testing.expectEqual(@as(?[]const u8, null), got.storage_format);
    }
}

test "an entry point lists the resources it statically uses, through calls, and not others" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\@group(0) @binding(0) var<storage, read_write> a: array<u32>;
        \\@group(0) @binding(1) var<storage, read_write> b: array<u32>;
        \\@group(0) @binding(2) var<storage, read_write> c: array<u32>;
        \\fn touch_b() { b[0] = 1u; }
        \\@compute @workgroup_size(1) fn first() { a[0] = 1u; touch_b(); }
        \\@compute @workgroup_size(1) fn second() { c[0] = 1u; }
    );
    try std.testing.expectEqual(@as(usize, 2), r.entry_points.len);
    try std.testing.expectEqualStrings("first", r.entry_points[0].name);
    try std.testing.expectEqual(@as(usize, 2), r.entry_points[0].resources.len);
    try std.testing.expectEqual(@as(u32, 0), r.entry_points[0].resources[0].binding);
    try std.testing.expectEqual(@as(u32, 1), r.entry_points[0].resources[1].binding);
    try std.testing.expectEqualStrings("second", r.entry_points[1].name);
    try std.testing.expectEqual(@as(usize, 1), r.entry_points[1].resources.len);
    try std.testing.expectEqual(@as(u32, 2), r.entry_points[1].resources[0].binding);
}

test "an f32 texture is unfilterable-float unless the entry point samples it, through calls and parameters" {
    // WebGPU's default pipeline layout: `float` only with a static use in a texture builtin that also takes a sampler.
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\@group(0) @binding(0) var loaded: texture_2d<f32>;
        \\@group(0) @binding(1) var direct: texture_2d<f32>;
        \\@group(0) @binding(2) var via_param: texture_2d<f32>;
        \\@group(0) @binding(3) var via_global: texture_2d<f32>;
        \\@group(0) @binding(4) var s: sampler;
        \\fn take(t: texture_2d<f32>, sm: sampler) -> vec4f { return textureSampleLevel(t, sm, vec2f(0.0), 0.0); }
        \\fn hand_on(t: texture_2d<f32>) -> vec4f { return take(t, s); }
        \\fn global_only() -> vec4f { return textureSampleLevel(via_global, s, vec2f(0.0), 0.0); }
        \\fn load_only(t: texture_2d<f32>) -> vec4f { return textureLoad(t, vec2i(0), 0); }
        \\@compute @workgroup_size(1) fn main() {
        \\  let a = load_only(loaded) + textureSampleLevel(direct, s, vec2f(0.0), 0.0) + hand_on(via_param) + global_only();
        \\}
        \\@compute @workgroup_size(1) fn other() { let a = textureLoad(direct, vec2i(0), 0) + load_only(via_param); }
    );
    const want_main = [_]reflect.SampleType{ .unfilterable_float, .float, .float, .float };
    for (want_main, r.entry_points[0].resources[0..4]) |w, got| try std.testing.expectEqual(w, got.sample_type);
    try std.testing.expectEqual(@as(usize, 2), r.entry_points[1].resources.len);
    for (r.entry_points[1].resources) |got| try std.testing.expectEqual(reflect.SampleType.unfilterable_float, got.sample_type);
}

test "an entry point lists each texture and sampler pair it samples together, through calls and parameters" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\@group(0) @binding(0) var a: texture_2d<f32>;
        \\@group(0) @binding(1) var b: texture_2d<f32>;
        \\@group(0) @binding(2) var s0: sampler;
        \\@group(1) @binding(0) var s1: sampler;
        \\fn take(t: texture_2d<f32>, sm: sampler) -> vec4f { return textureSampleLevel(t, sm, vec2f(0.0), 0.0); }
        \\fn hand_on(t: texture_2d<f32>) -> vec4f { return take(t, s1); }
        \\@compute @workgroup_size(1) fn main() {
        \\  let x = take(a, s0) + take(a, s0) + hand_on(a) + textureSampleLevel(b, s0, vec2f(0.0), 0.0);
        \\}
        \\@compute @workgroup_size(1) fn none() { let x = textureLoad(a, vec2i(0), 0); }
    );
    const got = r.entry_points[0].pairs;
    try std.testing.expectEqual(@as(usize, 3), got.len);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 0, .sampler_group = 0, .sampler_binding = 2 }, got[0]);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 0, .sampler_group = 1, .sampler_binding = 0 }, got[1]);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 1, .sampler_group = 0, .sampler_binding = 2 }, got[2]);
    try std.testing.expectEqual(@as(usize, 0), r.entry_points[1].pairs.len);
}

test "a function that samples the same texture and sampler parameters twice lists their pair once" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\@group(0) @binding(0) var a: texture_2d<f32>;
        \\@group(0) @binding(1) var s: sampler;
        \\fn twice(t: texture_2d<f32>, sm: sampler) -> vec4f { return textureSampleLevel(t, sm, vec2f(0.0), 0.0) + textureSampleLevel(t, sm, vec2f(1.0), 0.0); }
        \\@compute @workgroup_size(1) fn main() { let x = twice(a, s); }
    );
    try std.testing.expectEqual(@as(usize, 1), r.entry_points[0].pairs.len);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 0, .sampler_group = 0, .sampler_binding = 1 }, r.entry_points[0].pairs[0]);
}

test "a struct with a runtime-sized array counts one element toward the minimum binding size" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\struct S { n: u32, items: array<vec2f> }
        \\@group(0) @binding(0) var<storage, read> s: S;
        \\@compute @workgroup_size(1) fn main() { let x = s.items[0].x + f32(s.n); }
    );
    try std.testing.expectEqual(reflect.ResourceKind.read_only_storage_buffer, r.entry_points[0].resources[0].kind);
    try std.testing.expectEqual(@as(u64, 16), r.entry_points[0].resources[0].min_binding_size);
}

test "an entry point's immediate size is its variable's, rounded to 4 bytes; its slots leave the padding out" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const small = try reflectText(arena.allocator(),
        \\requires immediate_address_space;
        \\struct P { a: f32, b: vec3f, m: mat2x3f }
        \\var<immediate> p: P;
        \\var<immediate> q: vec2f;
        \\fn first() -> f32 { return p.a; }
        \\@fragment fn fs() -> @location(0) vec4f { return vec4f(first()); }
        \\@vertex fn vs() -> @builtin(position) vec4f { return vec4f(q, 0.0, 1.0); }
        \\@compute @workgroup_size(1) fn cs() {}
    );
    const eps = small.entry_points;
    // a at 0 (slot 0), b at 16 (slots 4-6), m at 32 (slots 8-10 and 12-14); 64 bytes in all.
    try std.testing.expectEqualStrings("fs", eps[0].name);
    try std.testing.expectEqual(@as(u32, 64), eps[0].immediate_size);
    try std.testing.expectEqual(@as(u32, 0b0111_0111_0111_0001), eps[0].immediate_slots);
    try std.testing.expectEqual(@as(u32, 8), eps[1].immediate_size);
    try std.testing.expectEqual(@as(u32, 0b11), eps[1].immediate_slots);
    try std.testing.expectEqual(@as(u32, 0), eps[2].immediate_size);
    try std.testing.expectEqual(@as(u32, 0), eps[2].immediate_slots);
}

test "locations are reflected with their type and interpolation, built-ins and workgroup sizes are not" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\struct VO {
        \\  @builtin(position) pos: vec4f,
        \\  @location(0) color: vec4f,
        \\  @location(1) @interpolate(flat) id: u32,
        \\  @location(2) @interpolate(linear, centroid) t: f32,
        \\  @location(3) @interpolate(perspective, sample) uv: vec2f,
        \\}
        \\@vertex fn vs(@builtin(vertex_index) i: u32, @location(0) p: vec3i) -> VO {
        \\  var o: VO;
        \\  o.pos = vec4f(f32(i + u32(p.x)));
        \\  return o;
        \\}
        \\@fragment fn fs(v: VO, @builtin(front_facing) f: bool) -> @location(0) vec4f { return v.color * v.t + vec4f(v.uv, 0.0, f32(v.id)); }
    );
    const vs = r.entry_points[0];
    try std.testing.expectEqual(wgsl.interface.Stage.vertex, vs.stage);
    try std.testing.expectEqual([3]u32{ 0, 0, 0 }, vs.workgroup_size);
    try std.testing.expectEqual(@as(usize, 1), vs.inputs.len);
    try std.testing.expectEqual(reflect.Io{ .location = 0, .scalar = .i32, .components = 3, .interpolation = .flat, .sampling = .first }, vs.inputs[0]);
    try std.testing.expectEqual(@as(usize, 4), vs.outputs.len);
    try std.testing.expectEqual(reflect.Io{ .location = 0, .scalar = .f32, .components = 4, .interpolation = .perspective, .sampling = .center }, vs.outputs[0]);
    try std.testing.expectEqual(reflect.Io{ .location = 1, .scalar = .u32, .components = 1, .interpolation = .flat, .sampling = .first }, vs.outputs[1]);
    try std.testing.expectEqual(reflect.Io{ .location = 2, .scalar = .f32, .components = 1, .interpolation = .linear, .sampling = .centroid }, vs.outputs[2]);
    try std.testing.expectEqual(reflect.Io{ .location = 3, .scalar = .f32, .components = 2, .interpolation = .perspective, .sampling = .sample }, vs.outputs[3]);
    const fs = r.entry_points[1];
    try std.testing.expectEqual(@as(usize, 4), fs.inputs.len);
    try std.testing.expectEqual(vs.outputs[3], fs.inputs[3]);
    try std.testing.expectEqual(@as(usize, 1), fs.outputs.len);
    try std.testing.expectEqual(@as(u32, 0), fs.outputs[0].location);
}

test "a binding array is reflected as its element with its count, and sampling an element samples the array" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\enable wgz_binding_arrays;
        \\@group(0) @binding(0) var t: binding_array<texture_2d<f32>, 4>;
        \\@group(0) @binding(4) var s: binding_array<sampler, 2>;
        \\@group(1) @binding(0) var loaded: binding_array<texture_2d<f32>, 3>;
        \\@group(1) @binding(3) var ints: binding_array<texture_2d<u32>, 2>;
        \\fn one(x: texture_2d<f32>, uv: vec2f) -> vec4f { return textureSampleLevel(x, s[1], uv, 0.0); }
        \\@compute @workgroup_size(1) fn main(@builtin(local_invocation_index) i: u32) {
        \\  let a = one(t[i], vec2f(0.5)) + textureLoad(loaded[i], vec2i(0), 0) + vec4f(textureLoad(ints[1], vec2i(0), 0));
        \\}
    );
    const res = r.entry_points[0].resources;
    try std.testing.expectEqual(@as(usize, 4), res.len);
    try std.testing.expectEqual(reflect.Resource{ .group = 0, .binding = 0, .kind = .sampled_texture, .sample_type = .float, .view_dimension = .@"2d", .count = 4 }, res[0]);
    try std.testing.expectEqual(reflect.Resource{ .group = 0, .binding = 4, .kind = .filtering_sampler, .count = 2 }, res[1]);
    try std.testing.expectEqual(reflect.Resource{ .group = 1, .binding = 0, .kind = .sampled_texture, .sample_type = .unfilterable_float, .view_dimension = .@"2d", .count = 3 }, res[2]);
    try std.testing.expectEqual(reflect.Resource{ .group = 1, .binding = 3, .kind = .sampled_texture, .sample_type = .uint, .view_dimension = .@"2d", .count = 2 }, res[3]);
    try std.testing.expectEqual(@as(usize, 1), r.entry_points[0].pairs.len);
    try std.testing.expectEqual(reflect.SamplePair{ .texture_group = 0, .texture_binding = 0, .sampler_group = 0, .sampler_binding = 4 }, r.entry_points[0].pairs[0]);
}

test "a fragment shader's inter-stage built-in inputs are reflected as a set; position and outputs are not in it" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\struct In { @builtin(front_facing) f: bool, @location(0) c: vec4f }
        \\@fragment fn all(i: In, @builtin(sample_index) s: u32, @builtin(sample_mask) m: u32, @builtin(position) p: vec4f) -> @location(0) vec4f {
        \\  return i.c + p + vec4f(select(0.0, f32(s + m), i.f));
        \\}
        \\@fragment fn mask_out() -> @builtin(sample_mask) u32 { return 1u; }
        \\@fragment fn facing(@builtin(front_facing) f: bool) {}
        \\@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f { return vec4f(f32(i)); }
    );
    const eps = r.entry_points;
    const bit = reflect.InterStageBuiltin.bit;
    try std.testing.expectEqual(bit(.front_facing) | bit(.sample_index) | bit(.sample_mask), eps[0].inter_stage_builtins);
    try std.testing.expectEqual(@as(u32, 0), eps[1].inter_stage_builtins);
    try std.testing.expectEqual(bit(.front_facing), eps[2].inter_stage_builtins);
    try std.testing.expectEqual(@as(u32, 0), eps[3].inter_stage_builtins);
}

test "a fragment shader's subgroup inputs are inter-stage built-ins, a compute shader's are not" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\enable subgroups;
        \\@fragment fn fs(@builtin(subgroup_invocation_id) i: u32, @builtin(subgroup_size) s: u32) -> @location(0) vec4f { return vec4f(f32(i + s)); }
        \\@compute @workgroup_size(1) fn cs(@builtin(subgroup_invocation_id) i: u32) {}
    );
    const bit = reflect.InterStageBuiltin.bit;
    try std.testing.expectEqual(bit(.subgroup_invocation_id) | bit(.subgroup_size), r.entry_points[0].inter_stage_builtins);
    try std.testing.expectEqual(@as(u32, 0), r.entry_points[1].inter_stage_builtins);
}

test "a vertex shader's clip distances and a fragment shader's two blend sources are reflected; the sources are outputs at location 0" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(),
        \\enable clip_distances;
        \\enable dual_source_blending;
        \\struct VO { @builtin(position) p: vec4f, @builtin(clip_distances) d: array<f32, 5>, @location(0) c: vec4f }
        \\struct FO { @location(0) @blend_src(0) a: vec4f, @location(0) @blend_src(1) b: vec4f }
        \\@vertex fn vs() -> VO { return VO(); }
        \\@fragment fn fs() -> FO { return FO(); }
        \\@fragment fn plain() -> @location(0) vec4f { return vec4f(); }
    );
    const eps = r.entry_points;
    try std.testing.expectEqual(@as(u32, 5), eps[0].clip_distances);
    try std.testing.expect(!eps[0].dual_source_blending);
    // The clip distances are a built-in, not a location: one output.
    try std.testing.expectEqual(@as(usize, 1), eps[0].outputs.len);
    try std.testing.expect(eps[1].dual_source_blending);
    try std.testing.expectEqual(@as(u32, 0), eps[1].clip_distances);
    try std.testing.expectEqual(@as(usize, 2), eps[1].outputs.len);
    for (eps[1].outputs) |o| try std.testing.expectEqual(@as(u32, 0), o.location);
    try std.testing.expect(!eps[2].dual_source_blending);
}

test "a module without entry points reflects nothing" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const r = try reflectText(arena.allocator(), "fn f() {}");
    try std.testing.expectEqual(@as(usize, 0), r.entry_points.len);
}

test "every WGSL texel format has its WGPUTextureFormat name and no other name is listed" {
    var n: usize = 0;
    for (resolve.table) |e| {
        if (e.kind != .texel_format) continue;
        n += 1;
        try std.testing.expect(reflect.webgpuTextureFormat(e.name) != null);
    }
    try std.testing.expectEqual(n, reflect.textureFormatNames().len);
    try std.testing.expectEqual(@as(?[]const u8, null), reflect.webgpuTextureFormat("not_a_format"));
}

test "an f16 location is reflected as f16" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The emitter does not take f16 yet, so the reflection is read from the IR directly.
    const result = try wgsl.compile(a, .{ .path = "t.wgsl", .text =
        \\enable f16;
        \\@fragment fn fs(@location(0) c: vec3h) -> @location(0) vec4h { return vec4h(c, 1.0); }
    });
    const r = try reflect.reflect(a, &result.module.?);
    try std.testing.expectEqual(reflect.Io{ .location = 0, .scalar = .f16, .components = 3, .interpolation = .perspective, .sampling = .center }, r.entry_points[0].inputs[0]);
    try std.testing.expectEqual(reflect.Scalar.f16, r.entry_points[0].outputs[0].scalar);
}
