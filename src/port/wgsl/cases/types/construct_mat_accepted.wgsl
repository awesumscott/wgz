// expect: accept
const a = mat2x2f(1, 2, 3, 4);
const b = mat2x2f(vec2f(), vec2f());
const c = mat2x3f(vec3f(), vec3f());
const d = mat2x2(1, 2, 3, 4);
const e = mat4x4f();
const f = mat3x2<f32>(1, 2, 3, 4, 5, 6);
const g = mat2x2f(mat2x2f());
fn h(x: f32) -> mat2x2f { return mat2x2f(x, 0, 0, x); }
