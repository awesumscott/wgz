// expect: reject 2:11 '300000000549775575777803994281145270272.0 * 2.0' cannot be represented as 'f32'
const a = mix(-3e38f, 3e38f, 2.0f);
