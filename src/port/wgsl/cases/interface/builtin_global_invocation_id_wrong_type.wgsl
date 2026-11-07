// expect: reject 2:38 store type of '@builtin(global_invocation_id)' must be 'vec3<u32>'
@compute @workgroup_size(1) fn main(@builtin(global_invocation_id) id: vec3f) {}
