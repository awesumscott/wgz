// expect: reject 2:36 duplicate location attribute
@fragment fn fs() -> @location(0) @location(0) vec4f { return vec4f(); }
