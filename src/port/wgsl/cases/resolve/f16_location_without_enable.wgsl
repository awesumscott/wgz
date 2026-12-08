// expect: reject 2:33 'f16' type used without 'f16' extension enabled
@fragment fn fs(@location(0) c: vec4h) -> @location(0) vec4f { return vec4f(c); }
