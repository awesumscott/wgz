// expect: reject 3:126 '@location' cannot be used by compute shaders
// naga: accept naga lets a compute shader return a location
@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) a: vec3u, @builtin(local_invocation_id) b: vec3<u32>) -> @location(0) f32 { return 0; }
