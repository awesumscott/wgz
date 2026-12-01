// expect: accept
struct In { a: f32, b: vec3f, c: vec2f, d: mat3x3f, e: array<vec3f, 2>, f: mat2x4f }
struct Out { x: In, y: array<In, 2>, z: u32, w: array<u32> }
@group(0) @binding(0) var<storage, read_write> o: Out;
