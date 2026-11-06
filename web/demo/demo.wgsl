struct U { offset: vec2f, aspect: f32, angle: f32 };
@group(0) @binding(0) var<uniform> u: U;
struct VOut { @builtin(position) pos: vec4f, @location(0) color: vec3f };
@vertex fn vs(@builtin(vertex_index) i: u32) -> VOut {
  var p = array<vec2f, 3>(vec2f(0.0, 0.6), vec2f(-0.6, -0.5), vec2f(0.6, -0.5));
  var c = array<vec3f, 3>(vec3f(1.0, 0.2, 0.2), vec3f(0.2, 1.0, 0.2), vec3f(0.3, 0.4, 1.0));
  let s = sin(u.angle);
  let k = cos(u.angle);
  let q = vec2f(p[i].x * k - p[i].y * s, p[i].x * s + p[i].y * k) * 0.5;
  var o: VOut;
  o.pos = vec4f(q.x / u.aspect + u.offset.x, q.y + u.offset.y, 0.0, 1.0);
  o.color = c[i];
  return o;
}
@fragment fn fs(v: VOut) -> @location(0) vec4f { return vec4f(v.color, 1.0); }
