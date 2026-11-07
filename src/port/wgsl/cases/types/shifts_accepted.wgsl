// expect: accept
const a = 1 << 62;
const b = -1 << 63;
const c = 1 >> 70;
const d = 1i >> 31u;
const e = -8 >> 1;
const f = -8i >> 1u;
const g = 0x80000000u >> 31u;
const h = 1 << 1u;
const i = vec2(1, 2) << vec2(1u, 2u);
const j = 1u << 31u;
