// expect: accept
fn f(x: vec3f, y: vec2f, i: vec2i, u: vec4u) {
  let a = cross(x, x) + normalize(x) + reflect(x, x) + vec3f(length(x), dot(x, x), length(x.x));
  let b = normalize(y) + reflect(y, y) + vec2f(length(y), dot(y, y));
  let c = dot(i, i) + i32(dot(u, u)) + dot(vec2(1, 2), i);
}
