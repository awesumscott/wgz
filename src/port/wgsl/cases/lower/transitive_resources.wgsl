// expect: accept
@group(0) @binding(0) var<uniform> u: vec4f;
@group(0) @binding(1) var<storage, read_write> out: array<f32>;
@group(1) @binding(0) var t: texture_2d<f32>;
@group(1) @binding(1) var s: sampler;
@group(2) @binding(0) var<storage> unused: array<u32>;
var<private> scratch: f32;
fn leaf(p: vec2f) -> vec4f { return textureSampleLevel(t, s, p, 0.0); }
fn mid(i: u32) { out[i] = leaf(u.xy).x + u.w; }
@compute @workgroup_size(4, 2) fn cs(@builtin(global_invocation_id) id: vec3u) { mid(id.x); scratch = 1.0; }
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f { return leaf(p.xy) + u; }
fn dead() -> u32 { return arrayLength(&unused); }
