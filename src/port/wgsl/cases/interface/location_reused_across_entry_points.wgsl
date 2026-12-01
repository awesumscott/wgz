// expect: accept
@fragment fn fs(@location(0) a: f32) -> @location(0) vec4f { return vec4f(a); }
@fragment fn fs2(@location(0) a: f32) -> @location(0) vec4f { return vec4f(a); }
