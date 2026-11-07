// expect: reject 3:18 '@interpolate' can only be used with '@location'
struct S { @location(0) a: f32 }
@fragment fn fs(@interpolate(flat) s: S) {}
