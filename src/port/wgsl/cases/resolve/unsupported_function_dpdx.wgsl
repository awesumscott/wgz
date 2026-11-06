// expect: unsupported dpdx
@fragment fn f(@location(0) x: f32) -> @location(0) vec4f { return vec4f(dpdx(x)); }
