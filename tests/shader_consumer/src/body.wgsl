// from body.wgsl
@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(tile) fn main(@builtin(global_invocation_id) id: vec3u) { data[id.x] = tile; }
