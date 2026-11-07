// expect: reject 2:11 '1000000015047466219876688855040.0 * 10000000000.0' cannot be represented as 'f32'
const a = 1e30f * 1e10f;
