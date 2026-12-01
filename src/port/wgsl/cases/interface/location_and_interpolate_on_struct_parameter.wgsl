// expect: reject 3:49 cannot apply '@location' to declaration of type 'S'
struct S { @location(0) a: f32 }
@fragment fn fs(@location(1) @interpolate(flat) s: S) {}
