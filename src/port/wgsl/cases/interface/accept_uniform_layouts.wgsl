// expect: accept
struct A { x: vec3f }
struct B { a: A, b: f32 }
struct C { x: vec3f, y: f32, z: mat3x3f, w: mat2x2f, v: mat4x3f, u: mat3x2f }
struct D { a: vec4f, b: f32 }
struct E { a: D, b: vec2f }
struct F { a: D, @align(16) b: vec2f }
struct G { @size(16) x: f32 }
struct H { a: G, b: f32 }
struct I { x: array<vec4f, 2> }
struct J { a: I, b: f32 }
struct K { a: array<vec4f, 2>, b: f32 }
struct L { x: K, y: f32 }
struct M { a: vec2f, b: mat2x2f, c: vec2f, d: mat3x2f }
@group(0) @binding(0) var<uniform> b: B;
@group(0) @binding(1) var<uniform> c: C;
@group(0) @binding(2) var<uniform> e: E;
@group(0) @binding(3) var<uniform> f: F;
@group(0) @binding(4) var<uniform> h: H;
@group(0) @binding(5) var<uniform> j: J;
@group(0) @binding(6) var<uniform> l: L;
@group(0) @binding(7) var<uniform> m: M;
@group(0) @binding(8) var<uniform> a1: array<vec3f, 2>;
@group(0) @binding(9) var<uniform> a2: array<vec4<u32>, 2>;
@group(0) @binding(10) var<uniform> a3: array<mat2x2f, 2>;
@group(0) @binding(11) var<uniform> a4: array<array<vec4f, 2>, 3>;
@group(0) @binding(12) var<uniform> a5: array<G, 3>;
@group(0) @binding(13) var<uniform> a6: array<B, 3>;
