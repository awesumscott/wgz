// expect: accept
// tint: reject  the oracle device lacks shader-f16
enable f16;
const k = f16(1.5f) + f16(2i) + f16(3u) + f16(true) + f16(4) + f16(0.25) + f16(1h);
const l = f32(k) + f32(i32(2.5h)) + f32(u32(-2.5h)) + f32(bool(0h));
fn f(x: f32, i: i32, u: u32, b: bool, h: f16) -> vec4f {
  let v = vec4h(f16(x), f16(i), f16(u), f16(b));
  let w = vec4f(v) + vec4f(f32(h), f32(i32(h)), f32(u32(h)), f32(bool(h)));
  let m = mat2x3h(mat2x3f(w.xyz, w.yzw));
  let n = mat2x3f(m);
  return w + vec4f(n[1], f32(k) + l) + vec4f(vec4i(v)) + vec4f(vec4u(v)) + vec4f(vec4<bool>(v));
}
