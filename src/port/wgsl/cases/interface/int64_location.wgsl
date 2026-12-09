// expect: unsupported 64-bit integer at a location
// naga: accept  naga takes a 64-bit integer at a location, which Vulkan and D3D12 have no input for
// tint: reject  Tint has no 64-bit integers
enable wgz_shader_int64;
@vertex fn vs(@location(0) a: u64) -> @builtin(position) vec4f { return vec4f(f32(a)); }
