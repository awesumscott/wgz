// expect: reject 2:25 cannot apply '@location' to declaration of type 'vec2<bool>'
struct S { @location(0) a: vec2<bool> }
@fragment fn fs(s: S) {}
