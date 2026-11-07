// expect: accept
@vertex fn vs(@location(0) a: i32, @location(1) b: u32, @location(2) c: vec3<u32>, @location(3) d: vec4<i32>) -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs() -> @location(0) vec4<u32> { return vec4<u32>(); }
