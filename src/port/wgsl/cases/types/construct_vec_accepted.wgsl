// expect: accept
const a = vec3();
const b = vec3<f32>(vec3<u32>());
const c = vec4f(vec2f(), vec2f());
const d = vec4f(vec3f(), 1.0);
const e = vec4f(vec3f(), 1);
const f = vec3(1, 2.0, 3);
const g = vec2<bool>(true);
const h = vec2<i32>(vec2f(1.5, -2.5));
const i = vec2<u32>(vec2<i32>(-1, 2));
const j = vec3f(1);
const k = vec3f(1, 2, 3);
const l = vec3i(1, 2, 3);
const m = vec3u(vec2u(1), 3);
const n = vec2(1u, 2u);
const o = vec2(vec2(true, false));
fn p(x: f32, y: f32) -> vec4f { return vec4f(x, vec2f(y), 1); }
