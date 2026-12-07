//! The compute shaders of `d3d12/compute_tests.zig`, a shader set the build compiles as a consumer's (`shaderSetModule`) into the
//! port's unit tests as `d3d12_test_shaders`, SPIR-V and DXIL. Each `pub` byte string is one shader.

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

/// A vertex shader, which a compute pipeline refuses.
pub const vertex =
    \\@vertex fn main() -> @builtin(position) vec4f { return vec4f(0.0, 0.0, 0.0, 1.0); }
;
