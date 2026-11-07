// expect: accept
const a = abs(-1) + max(1, 2) + min(3, 2) + clamp(5, 1, 3);
const b = sqrt(16.0) + sin(0.0) + cos(0.0) + floor(1.5) + round(2.5) + fract(1.25) + step(0.5, 1.0);
const c = atan2(1.0, 1.0) + pow(2.0, 10.0) + exp(1.0) + log(2.718) + inverseSqrt(4.0) + cosh(1.0) + length(3.0);
const d = dot(vec3(1.0, 2.0, 3.0), vec3(4.0, 5.0, 6.0)) + length(vec2(3.0, 4.0));
const e = cross(vec3(1.0, 0.0, 0.0), vec3(0.0, 1.0, 0.0)) + normalize(vec3(0.0, 2.0, 0.0));
const f = select(1, 2, true) + select(1, 2, false);
const g = max(vec2(1, 2), vec2(2, 1)) + vec2(min(vec2f(1, 2), vec2f(2, 1)).x);
const h = dot(vec2u(1, 2), vec2u(3, 4)) + u32(abs(-3i)) + max(1u, 2u) + u32(min(vec2i(5, 6), vec2i(6, 5)).y);
const i = abs(vec2(-1.5, 2.0)) + sqrt(vec2f(4, 9)) + select(vec2f(1), vec2f(2), vec2(true, false));
