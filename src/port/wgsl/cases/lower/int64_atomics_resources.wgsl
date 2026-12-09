// expect: accept
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64, wgz_shader_int64_atomics, wgz_binding_arrays;
struct U { m: vec4f }
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<storage, read_write> counter: atomic<u64>;
@group(0) @binding(2) var t: texture_2d<f32>;
@group(0) @binding(3) var s: sampler;
@group(0) @binding(4) var out: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(5) var ts: binding_array<texture_2d<f32>, 2>;
@group(0) @binding(7) var<storage, read> readable: array<u32, 4>;
var<workgroup> w: atomic<u64>;
@compute @workgroup_size(2) fn main(@builtin(local_invocation_index) i: u32) {
  atomicAdd(&w, 1lu);
  let c = textureSampleLevel(t, s, vec2f(0.5), 0.0) + textureLoad(ts[i % 2u], vec2i(0), 0);
  atomicAdd(&counter, u64(c.x * 100.0) + u64(u.m.x) + u64(readable[i]));
  textureStore(out, vec2i(0), c);
}
