// expect: reject 3:30 cannot apply '@location' to declaration of type 'S'
struct S { @location(0) a: f32 }
@fragment fn fs(@location(0) s: S) {}
