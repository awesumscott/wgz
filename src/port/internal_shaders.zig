//! The port's own shaders, a shader set the build compiles into the port as `port_shaders` (SPIR-V and DXIL, for the backends
//! compiled in). The build runs this file on the host (`src/build/shader_dump.zig`), so it imports nothing; each `pub` byte string
//! is one shader, its text in a `.wgsl` file beside this one, which the build's WGSL corpus also holds (`corpus_files`), so the
//! front end's corpus tests, the validators and the oracles see it.

/// The pre-pass of indirect draws and dispatches (`indirect.zig`): one invocation per argument record. It reads the records a copy
/// put at word `job.src` of `data`, `job.stride` words apart, and writes them at word `job.dst`, packed, each led by `job.constants`
/// words of the backend's system constants (D3D12's first vertex and first instance, or a dispatch's size). On the way it makes a
/// call WebGPU says does nothing do nothing: a draw with a nonzero first instance on a device without `indirect_first_instance`
/// (no instances, and the word zeroed, which Vulkan requires of the record without the feature), an indexed draw whose indices run past the `job.limit` indices bound (no indices, no instances), and a dispatch
/// with a count above `job.limit` (no workgroups). With `job.count_src` not `0xffffffff` the number of records drawn is the word
/// there, at most `job.count`, and lands at word `job.count_dst`.
pub const indirect_prepass = @embedFile("indirect_prepass.wgsl");
