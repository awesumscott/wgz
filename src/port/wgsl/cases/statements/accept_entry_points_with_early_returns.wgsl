// expect: accept
struct VOut { @builtin(position) p: vec4f, @location(0) uv: vec2f }
@vertex fn vs(@builtin(vertex_index) i: u32) -> VOut {
  var o: VOut;
  o.p = vec4f(0, 0, 0, 1);
  if (i == 0u) { o.uv = vec2f(1.0); return o; }
  o.uv = vec2f(0);
  return o;
}
@fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {
  if (p.x < 0.0) { discard; }
  return vec4f(1);
}
@group(0) @binding(0) var w: texture_storage_2d<rgba8unorm, write>;
@compute @workgroup_size(8, 8) fn cs(@builtin(global_invocation_id) id: vec3u) {
  textureStore(w, vec2i(id.xy), vec4f(1));
  for (var i = 0; i < 4; i++) {
    for (var j = 0; j < 4; j++) {
      if (j == 2) { break; }
      if (i == 1) { continue; }
    }
  }
}
