// expect: reject 3:10 no matching constructor for 'vec4<f32>(vec2<f32>, f32, f32, abstract-int)'
@fragment fn fs(@location(0) p: vec2f, @location(1) q: f32) -> @location(0) vec4f {
  return vec4f(fwidth(p), fwidth(q), fwidth(1.0), 1);
}
