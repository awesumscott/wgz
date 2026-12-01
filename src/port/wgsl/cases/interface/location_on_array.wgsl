// expect: reject 2:30 cannot apply '@location' to declaration of type 'array<f32, 2>'
@fragment fn fs(@location(0) a: array<f32, 2>) {}
