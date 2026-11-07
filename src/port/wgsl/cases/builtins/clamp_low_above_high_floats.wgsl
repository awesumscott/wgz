// expect: reject 2:11 clamp called with 'low' (3.0) greater than 'high' (2.0)
const a = clamp(1.0, 3.0, 2.0);
