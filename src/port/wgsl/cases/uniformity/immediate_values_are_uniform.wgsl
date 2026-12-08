// expect: accept
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
var<immediate> c: vec4f;
@fragment fn fs() -> @location(0) vec4f {
    if (c.x > 0.5) {
        return textureSample(t, s, c.yz);
    }
    return vec4f(0.0);
}
