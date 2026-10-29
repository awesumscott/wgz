# Zig WebGPU port (exploration)

A standalone Zig implementation of the `webgpu.h` subset wgz calls, selectable at build time beside the pinned wgpu-native. wgpu-native stays the default; the port can be partial and grow. Not started; nothing here is binding until a first milestone runs.

## Why

- Size: wgpu-native is about 11 MB of the 11 MB ReleaseSmall Win32 demo; wgz itself is about 50 KB (ReleaseSmall web demo wasm). The port carries only what wgz calls, one backend per target, and no shader compiler at runtime.
- Differential testing: the same wgz tests and selftests against two independent implementations; a disagreement is a bug in one, or wgz leaning on a wgpu quirk instead of the spec. Worth having even if the port never ships.
- One language to the driver: one debugger, Zig safety checks in Debug, no Rust unwinding across the C boundary, no 37-54 MB static archives.
- Built from source for any Zig target, with no binary downloads.
- Deeper fault injection (real allocation failure, device loss mid-submit, hung fences) than `gpu.fault`'s wrapper-level seam.
- Frame pacing, present latency and the poll model chosen for `frame_loop` rather than worked around.

## Scope

- The API surface is the import list `web-coverage` already maintains (88 `wgpu*` functions today): the port is the native counterpart of `web/wgz.js`, and the same arity check can cover it.
- Not a general WebGPU implementation: no functions wgz does not call, no WebGPU conformance claim beyond what the suites below measure.

## Shaders: compiled at build time

Every consumer's WGSL is fixed at build time (`@embedFile`), so compiling it on the device is pure overhead. The port's WGSL front end (parse, validate) and SPIR-V emitter run as a build step; the binary carries SPIR-V blobs and no compiler. Web is unchanged: it hands the same WGSL to the browser, so consumers still write one shader.

- Validation errors move to build time on native while staying runtime on web; the WGSL front end should report them in the same terms the browser does, so one shader fails the same way in both places.
- Front-end coverage is the WGSL consumers actually write, extended on demand, with each construct tested against naga's and Tint's acceptance.
- The runtime path for shader text (`createShaderModule` with WGSL) is a build error in a port build, not a silent fallback, so nothing sneaks a compiler back in.

Borrowed from eeepc's render-lowering model ("fixed code, only data varies", the compiler on the build machine). Not borrowed: its no-shading-language stance; WGSL is required by the web target.

## Backends

Vulkan first: SPIR-V is a documented binary format a Zig emitter can produce directly, and Vulkan runs on lavapipe inside `zig build test` and on real GPUs on Windows and Linux. D3D12 needs DXIL (LLVM bitcode, in practice Microsoft's DXC) and Metal compiles MSL on the device or needs a Mac-built metallib, so each is its own later decision. Backends are selected at comptime per target and the rest is compiled out; wgpu-native ships all of them in every binary.

## Testing

- Differential: wgz's suites (`test`, `test-windows`, `web-smoke`) run against both implementations behind a build option.
- Output comparison has one comparator with a tolerance argument (`tol = 0` where output must be bitwise-equal: copies, clears, integer formats; a stated per-test tolerance where implementations legitimately differ: blending, filtering, rasterization rules). One mechanism, per-test numbers; never two harnesses that can disagree about something else. Same design as eeepc's `compareRegion`.
- Acid-style scenes: a few composite scenes, each a grid of tiles with one feature per tile (blend modes, depth and stencil, MSAA resolve, texture formats and sampling, compute writes, buffer mapping), rendered by every target: wgpu-native on lavapipe, D3D12 and Vulkan on the real GPU, Chromium in `web-smoke`, and the port. Each tile is compared to a reference within its tolerance and reported by name, so a failure says which feature on which target; the whole scene is also saved as an image to look at. The reference is wgpu-native's output, reviewed once by eye and checked in; a target that disagrees is investigated, not re-baselined.

## First milestone

The 88-function subset on Vulkan, with build-time SPIR-V, passing `zig build test` with a build option selecting the port, plus the first Acid scene matching wgpu-native on lavapipe.
