// expect: reject 2:11 clamp called with 'low' (5) greater than 'high' (4)
const a = clamp(vec2(1, 1), vec2(0, 5), vec2(2, 4));
