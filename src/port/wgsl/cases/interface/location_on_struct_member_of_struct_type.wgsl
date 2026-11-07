// expect: reject 3:25 cannot apply '@location' to declaration of type 'A'
struct A { x: f32 }
struct S { @location(0) a: A }
@fragment fn fs(s: S) {}
