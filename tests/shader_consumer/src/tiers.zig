//! A set with a variant of each tier (docs/design/native-features.md, "Shaders"): every build gets the web-tier one, only the port
//! gets the native-tier one, and the others get `ShaderCode.unavailable` in its place.

/// Needs `shader_f16`, a WebGPU feature.
pub const web_variant = "enable f16;\n@compute @workgroup_size(4) fn main() {}\n";

/// Needs `binding_arrays`, which only the port has.
pub const native_variant = "enable wgz_binding_arrays;\n@compute @workgroup_size(5) fn main() {}\n";
