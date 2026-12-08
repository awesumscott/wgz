// expect: reject 4:75 no matching call to 'fwidth(f16)'
// tint: reject  the oracle device lacks shader-f16
enable f16;
@fragment fn fs(@location(0) x: f16) -> @location(0) vec4f { return vec4f(fwidth(x)); }
