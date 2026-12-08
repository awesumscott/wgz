//! The shaders of `d3d12/compute_tests.zig` and `d3d12/render_tests.zig`, a shader set the build compiles as a consumer's (`shaderSetModule`) into the
//! port's unit tests as `d3d12_test_shaders`, SPIR-V and DXIL. Each `pub` byte string is one shader.
const std = @import("std");

/// Every invocation writes the dispatch's size (`num_workgroups`, a root constant on D3D12) to words 0 to 2, and its flat global
/// index plus one to word 4 plus that index. A workgroup is 2 by 1 by 1.
pub const dispatch_info =
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(2, 1, 1) fn main(@builtin(global_invocation_id) id: vec3u, @builtin(num_workgroups) n: vec3u) {
    \\  out[0] = n.x;
    \\  out[1] = n.y;
    \\  out[2] = n.z;
    \\  let flat = id.x + id.y * n.x * 2u + id.z * n.x * 2u * n.y;
    \\  out[4u + flat] = flat + 1u;
    \\}
;

/// `dst[i] = src[i] * factor + offset` for every word of `src`, over two groups: a uniform buffer and a read-only storage buffer,
/// then a storage buffer.
pub const scale =
    \\struct Params { factor: u32, offset: u32 }
    \\@group(0) @binding(0) var<uniform> params: Params;
    \\@group(0) @binding(1) var<storage, read> src: array<u32>;
    \\@group(1) @binding(0) var<storage, read_write> dst: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\  if (id.x < arrayLength(&src)) { dst[id.x] = src[id.x] * params.factor + params.offset; }
    \\}
;

/// Writes the immediates' four words of data to words 0 to 3; `b` leaves a padding slot before it, which need not be set.
pub const immediates =
    \\requires immediate_address_space;
    \\struct P { a: u32, b: vec2u, c: u32 }
    \\var<immediate> p: P;
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(1) fn main() {
    \\  out[0] = p.a;
    \\  out[1] = p.b.x;
    \\  out[2] = p.b.y;
    \\  out[3] = p.c;
    \\}
;

/// Adds one to every word of a storage buffer, 64 words a workgroup.
pub const increment =
    \\@group(0) @binding(0) var<storage, read_write> data: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = data[id.x] + 1u; }
;

/// Copies an 8 by 8 sampled texture into a storage texture with red and blue swapped, sampling texel centres (with a nearest
/// sampler, each texel exactly).
pub const swizzle =
    \\@group(0) @binding(0) var src: texture_2d<f32>;
    \\@group(0) @binding(1) var dst: texture_storage_2d<rgba8unorm, write>;
    \\@group(0) @binding(2) var smp: sampler;
    \\@compute @workgroup_size(4, 4) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\  let uv = (vec2f(id.xy) + 0.5) / 8.0;
    \\  textureStore(dst, vec2i(id.xy), textureSampleLevel(src, smp, uv, 0.0).bgra);
    \\}
;

/// Workgroup memory starts zeroed (the emitter has the invocations share the zeroing, then waits at a barrier): each invocation
/// of a 64-wide workgroup `g` adds to its own slot of one array and reads another invocation's slot of an array none stores, so
/// `out[64 g + i] = i + g`.
pub const workgroup =
    \\var<workgroup> tile: array<u32, 64>;
    \\var<workgroup> untouched: array<u32, 64>;
    \\@group(0) @binding(0) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  tile[i] = tile[i] + i + g.x;
    \\  out[g.x * 64u + i] = tile[i] + untouched[63u - i];
    \\}
;

/// The synchronization built-ins. A workgroup of 64 sums its 64 words of `src` in group-shared memory, halving the active
/// invocations behind a `workgroupBarrier` each step, and every invocation gets the sum through `workgroupUniformLoad`. Then
/// invocation `i` writes `sum + i` to the first half of its workgroup's 128 words of `out` and, after `storageBarrier`, the word
/// invocation `63 - i` wrote plus one to the second half.
pub const reduce =
    \\var<workgroup> partial: array<u32, 64>;
    \\var<workgroup> total: u32;
    \\@group(0) @binding(0) var<storage, read> src: array<u32>;
    \\@group(0) @binding(1) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(64) fn main(@builtin(local_invocation_index) i: u32, @builtin(workgroup_id) g: vec3u) {
    \\  partial[i] = src[g.x * 64u + i];
    \\  for (var stride = 32u; stride > 0u; stride = stride / 2u) {
    \\    workgroupBarrier();
    \\    if (i < stride) { partial[i] += partial[i + stride]; }
    \\  }
    \\  if (i == 0u) { total = partial[0]; }
    \\  let sum = workgroupUniformLoad(&total);
    \\  let base = g.x * 128u;
    \\  out[base + i] = sum + i;
    \\  storageBarrier();
    \\  textureBarrier();
    \\  if (sum > 0u) { out[base + 64u + i] = out[base + 63u - i] + 1u; }
    \\}
;

/// A vertex shader, which a compute pipeline refuses.
pub const vertex =
    \\@vertex fn main() -> @builtin(position) vec4f { return vec4f(0.0, 0.0, 0.0, 1.0); }
;

// ---------------------------------------------------------------- render (`d3d12/render_tests.zig`)

/// Positions (`float32x2`, slot 0) and colours (`unorm8x4`, slot 1) from two vertex buffers, each vertex its colour.
pub const vertex_color =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) color: vec4f }
    \\@vertex fn vs(@location(0) p: vec2f, @location(1) color: vec4f) -> Out { return Out(vec4f(p, 0.5, 1.0), color); }
    \\@fragment fn fs(@location(0) color: vec4f) -> @location(0) vec4f { return color; }
;

/// Each vertex is a point on pixel (`vertex_index`, `instance_index`) of a 16 by 4 target, coloured `(vertex_index,
/// instance_index, 0, 255) / 255`: what WGSL's built-ins are, read back.
pub const index_points =
    \\struct Out { @builtin(position) pos: vec4f, @location(0) @interpolate(flat) id: vec2u }
    \\@vertex fn vs(@builtin(vertex_index) v: u32, @builtin(instance_index) i: u32) -> Out {
    \\  return Out(vec4f((f32(v) + 0.5) / 8.0 - 1.0, 1.0 - (f32(i) + 0.5) / 2.0, 0.0, 1.0), vec2u(v, i));
    \\}
    \\@fragment fn fs(@location(0) @interpolate(flat) id: vec2u) -> @location(0) vec4f {
    \\  return vec4f(f32(id.x), f32(id.y), 0.0, 255.0) / 255.0;
    \\}
;

/// A triangle over the whole target at clip-space w 2 (so z 0.25 after the divide); the fragment writes `position.w` and
/// `position.z`.
pub const frag_w =
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  let p = vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0;
    \\  return vec4f(p * 2.0, 0.5, 2.0);
    \\}
    \\@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f { return vec4f(pos.w, pos.z, 0.0, 1.0); }
;

/// A triangle over the whole target that copies the texel of `src` at twice its pixel: rendering mip 1 of a texture from a view
/// of its mip 0.
pub const half_mip =
    \\@group(0) @binding(0) var src: texture_2d<f32>;
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  return vec4f(vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0, 0.0, 1.0);
    \\}
    \\@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f { return textureLoad(src, vec2i(pos.xy) * 2, 0); }
;

/// A triangle over the whole target at the depth and in the colour a uniform gives.
pub const flat_depth =
    \\struct Params { color: vec4f, z: f32 }
    \\@group(0) @binding(0) var<uniform> params: Params;
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  return vec4f(vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0, params.z, 1.0);
    \\}
    \\@fragment fn fs() -> @location(0) vec4f { return params.color; }
;

/// A triangle over the whole target from `vertex_index` whose colour's red is the sum of `n` `f32` attributes (locations 0 to
/// n - 1) and green `instance_index`: as many attributes as `maxVertexAttributes` allows, and both built-ins besides.
fn attributes(comptime n: u32) []const u8 {
    comptime {
        var fields: []const u8 = "";
        var sum: []const u8 = "0.0";
        for (0..n) |k| {
            fields = fields ++ std.fmt.comptimePrint(", @location({d}) a{d}: f32", .{ k, k });
            sum = sum ++ std.fmt.comptimePrint(" + in.a{d}", .{k});
        }
        return "struct In { @builtin(vertex_index) v: u32, @builtin(instance_index) i: u32" ++ fields ++ " }\n" ++
            "struct Out { @builtin(position) pos: vec4f, @location(0) color: vec4f }\n" ++
            "@vertex fn vs(in: In) -> Out {\n" ++
            "  let p = vec2f(f32((in.v << 1u) & 2u), f32(in.v & 2u)) * 2.0 - 1.0;\n" ++
            "  return Out(vec4f(p, 0.0, 1.0), vec4f(" ++ sum ++ ", f32(in.i), 0.0, 1.0));\n" ++
            "}\n" ++
            "@fragment fn fs(@location(0) color: vec4f) -> @location(0) vec4f { return color; }\n";
    }
}

/// `attributes` at D3D12's `maxVertexAttributes`, 30: the 32 input registers less the two the built-ins take.
pub const attributes_30 = attributes(30);
/// `attributes` at D3D12's 32 input registers, which leaves the built-ins none.
pub const attributes_32 = attributes(32);

/// Reads one `r32uint` texture through a read-only storage binding and a sampled one at once: word `y * 4 + x` of `out` is the
/// texel at (x, y) through the first plus twice it through the second. A workgroup is 4 by 4.
pub const read_both =
    \\@group(0) @binding(0) var ro: texture_storage_2d<r32uint, read>;
    \\@group(0) @binding(1) var sm: texture_2d<u32>;
    \\@group(0) @binding(2) var<storage, read_write> out: array<u32>;
    \\@compute @workgroup_size(4, 4) fn main(@builtin(global_invocation_id) id: vec3u) {
    \\  let p = vec2i(id.xy);
    \\  out[id.y * 4u + id.x] = textureLoad(ro, p).r + textureLoad(sm, p, 0).r * 2u;
    \\}
;

/// The fragments of a draw read a colour from a read-only storage buffer, write it to a storage texture at their pixel, and
/// return it: storage in the fragment stage. The vertices are a triangle over the whole target (as a line list, its first edge).
pub const fragment_storage =
    \\@group(0) @binding(0) var<storage, read> colour: vec4f;
    \\@group(0) @binding(1) var w: texture_storage_2d<rgba8unorm, write>;
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  return vec4f(vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0, 0.0, 1.0);
    \\}
    \\@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    \\  textureStore(w, vec2i(pos.xy), colour);
    \\  return colour;
    \\}
;

/// A triangle over the whole target whose red is the depth texel of `d` (a depth-only view) under each pixel.
pub const sample_depth =
    \\@group(0) @binding(0) var d: texture_2d<f32>;
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  return vec4f(vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0, 0.0, 1.0);
    \\}
    \\@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    \\  return vec4f(textureLoad(d, vec2i(pos.xy), 0).r, 0.0, 0.0, 1.0);
    \\}
;

/// A triangle over the whole target whose red is the stencil texel of `s` (a stencil-only view) under each pixel, over 255.
pub const sample_stencil =
    \\@group(0) @binding(0) var s: texture_2d<u32>;
    \\@vertex fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4f {
    \\  return vec4f(vec2f(f32((v << 1u) & 2u), f32(v & 2u)) * 2.0 - 1.0, 0.0, 1.0);
    \\}
    \\@fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    \\  return vec4f(f32(textureLoad(s, vec2i(pos.xy), 0).r) / 255.0, 0.0, 0.0, 1.0);
    \\}
;
