// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
const a = sqrt(4h) + abs(-2h) + max(1h, 3) + clamp(5h, 0, 1) + floor(2.5h) + round(2.5h) + pow(2h, 3h) + length(vec2h(3, 4)) + dot(vec2h(1, 2), vec2h(3, 4)) + exp(1h) + log(2h) + cos(0h) + step(1h, 2h);
const b = cross(vec3h(1, 0, 0), vec3h(0, 1, 0)) + normalize(vec3h(0, 0, 2)) + select(vec3h(), vec3h(1), true);
fn f() -> vec3h { return b * a; }
