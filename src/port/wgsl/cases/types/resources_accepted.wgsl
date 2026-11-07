// expect: accept
struct U { m: mat4x4f, v: vec4f, k: array<vec4f, 4> }
struct B { n: u32, data: array<f32> }
@group(0) @binding(0) var<uniform> u: U;
@group(0) @binding(1) var<storage, read> s: B;
@group(0) @binding(2) var<storage, read_write> w: array<vec4u>;
@group(0) @binding(3) var t: texture_2d<f32>;
@group(0) @binding(4) var ti: texture_2d<i32>;
@group(0) @binding(5) var smp: sampler;
@group(0) @binding(6) var out: texture_storage_2d<rgba8unorm, write>;
@group(0) @binding(7) var rw: texture_storage_2d<r32float, read_write>;
var<private> p: array<mat2x2f, 2>;
var<workgroup> wg: array<f32, 64>;
fn f(i: u32) -> f32 {
	let a = u.m * u.v + u.k[i];
	let b = s.data[i] + f32(w[i].x);
	let c = p[1][0][1] + wg[i];
	return a.x + b + c;
}
