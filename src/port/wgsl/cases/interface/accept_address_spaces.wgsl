// expect: accept
struct U { a: f32, b: vec3f, c: array<vec4f, 2> }
struct S { n: u32, data: array<vec4f> }
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<storage> s: S;
@group(0) @binding(2) var<storage, read> r: array<u32>;
@group(0) @binding(3) var<storage, read_write> w: array<vec4f>;
@group(0) @binding(4) var t: texture_2d<f32>;
@group(0) @binding(5) var sm: sampler;
@group(0) @binding(6) var st: texture_storage_2d<rgba8unorm, write>;
var<private> p: array<f32, 4>;
var<private> q = 1.5;
var<workgroup> g: array<vec4f, 8>;
var<workgroup> h: vec2<bool>;
