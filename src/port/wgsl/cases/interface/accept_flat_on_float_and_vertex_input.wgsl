// expect: accept
@vertex fn vs(@location(0) @interpolate(flat) a: f32) -> @builtin(position) vec4f { return vec4f(); }
@fragment fn fs() -> @location(0) @interpolate(flat) vec4f { return vec4f(); }
