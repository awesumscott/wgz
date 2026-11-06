// expect: accept
@group(0) @binding(0) var<storage, read_write> g: array<f32>;
@group(0) @binding(1) var<uniform> u: vec4f;
@group(0) @binding(2) var t: texture_storage_2d<r32float, write>;
var<private> p: f32;
fn f() { var l: f32; }
