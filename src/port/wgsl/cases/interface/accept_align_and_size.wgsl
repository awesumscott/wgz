// expect: accept
struct B { @align(8) a: f32, @size(8) b: f32, @align(16) @size(32) c: vec3f, @align(65536) d: u32 }
@group(0) @binding(0) var<storage> u: B;
