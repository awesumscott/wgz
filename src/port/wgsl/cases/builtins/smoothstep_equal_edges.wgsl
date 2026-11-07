// expect: reject 2:11 smoothstep called with 'low' (1.0) equal to 'high' (1.0)
const a = smoothstep(1.0, 1.0, 0.5);
