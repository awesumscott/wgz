// expect: accept
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
struct In { x: f32 }
struct P { tint: vec4f, offset: vec2f, scale: f32, inner: In, n: u32 }
var<immediate> p: P;
var<immediate> q: vec4f;
fn read() -> vec4f { return p.tint * p.scale; }
@vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    return vec4f(p.offset + vec2f(f32(i % 2u), f32(i / 2u)), p.inner.x, f32(p.n));
}
@fragment fn fs() -> @location(0) vec4f { return read(); }
@compute @workgroup_size(1) fn cs() { let v = q; }
