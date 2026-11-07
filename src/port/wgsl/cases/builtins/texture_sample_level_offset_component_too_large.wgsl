// expect: reject 5:58 each component of the offset argument must be at least -8 and at most 7. offset component 0 is 8
// naga: accept  naga does not reject this
@group(0) @binding(0) var t: texture_2d<f32>;
@group(0) @binding(1) var s: sampler;
fn f() { let a = textureSampleLevel(t, s, vec2f(0), 0.0, vec2(8, 8)); }
