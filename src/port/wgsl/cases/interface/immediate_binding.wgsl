// expect: reject 4:23 non-resource variables must not have '@group' or '@binding' attributes
// naga: reject  naga knows var<immediate> but not `requires immediate_address_space`
requires immediate_address_space;
@group(0) @binding(0) var<immediate> c: vec4f;
@fragment fn fs() -> @location(0) vec4f { return c; }
