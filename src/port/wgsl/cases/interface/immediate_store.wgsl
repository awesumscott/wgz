// expect: reject 5:45 cannot store into a read-only type 'ref<immediate, vec4<f32>, read>'
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
var<immediate> c: vec4f;
@fragment fn fs() -> @location(0) vec4f { c = vec4f(1.0); return c; }
