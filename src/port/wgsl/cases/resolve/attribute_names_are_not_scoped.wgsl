// expect: accept
const flat = 1;
const position = 2;
@fragment fn fs(@builtin(position) p: vec4f, @location(0) @interpolate(flat) i: u32) -> @location(0) vec4f { return vec4f(f32(i) + p.x + f32(flat + position)); }
