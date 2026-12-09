//! A set with a variant of each tier (docs/design/native-features.md, "Shaders"): every build gets the web-tier one, only the port
//! gets the native-tier one, and the others get `ShaderCode.unavailable` in its place.

/// Needs `shader_f16`, a WebGPU feature.
pub const web_variant = "enable f16;\n@compute @workgroup_size(4) fn main() {}\n";

/// Needs `binding_arrays`, which only the port has.
pub const native_variant = "enable wgz_binding_arrays;\n@compute @workgroup_size(5) fn main() {}\n";

/// Needs `shader_int64`, which only the port has.
pub const int64_variant = "enable wgz_shader_int64;\n@compute @workgroup_size(6) fn main() { var x = 1lu; x = x << 40u; }\n";

/// Needs `shader_int64` and `shader_int64_atomics`.
pub const int64_atomics_variant = "enable wgz_shader_int64, wgz_shader_int64_atomics;\nvar<workgroup> w: atomic<u64>;\n@compute @workgroup_size(7) fn main() { atomicAdd(&w, 1lu); }\n";
