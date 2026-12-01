// expect: accept
const a = array<f32, 3>();
const b = array(1, 2.0);
const c = array(1, 2u);
const d = array<f32, 2>(1, 2);
const e = array<vec2f, 2>(vec2f(), vec2f(1));
const f = array(vec2f(), vec2f(1));
const g = array<array<i32, 2>, 2>();
