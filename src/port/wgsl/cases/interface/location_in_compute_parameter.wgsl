// expect: reject 3:38 '@location' cannot be used by compute shaders
// naga: accept naga lets a compute shader take a location
@compute @workgroup_size(1) fn main(@location(0) a: f32) {}
