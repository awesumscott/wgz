// expect: reject 2:11 cannot apply '@location' to declaration of type 'mat2x2<f32>'
@fragment fn fs() -> @location(0) mat2x2f { return mat2x2f(); }
