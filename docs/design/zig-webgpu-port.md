# Zig WebGPU port (exploration)

A standalone Zig implementation of the `webgpu.h` subset wgz calls, selectable at build time beside the pinned wgpu-native. wgpu-native stays the default; the port can be partial and grow. The first milestone is met (below); the size is measured.

## Why

- Size: measured below, 11.05 MB on wgpu-native against 0.80 MB on the port for the ReleaseSmall Win32 demo. The port carries only what wgz calls, one backend per target, and no shader compiler at runtime.
- Differential testing: the same wgz tests and selftests against two independent implementations; a disagreement is a bug in one, or wgz leaning on a wgpu quirk instead of the spec. Worth having even if the port never ships.
- One language to the driver: one debugger, Zig safety checks in Debug, no Rust unwinding across the C boundary, no 37-54 MB static archives.
- Built from source for any Zig target, with no binary downloads.
- Deeper fault injection (real allocation failure, device loss mid-submit, hung fences) than `gpu.fault`'s wrapper-level seam.
- Frame pacing, present latency and the poll model chosen for `frame_loop` rather than worked around.

## Scope

- The API surface is the import list `web-coverage` already maintains: the port is the native counterpart of `web/wgz.js`, and the same check covers it.
- Not a general WebGPU implementation: no functions wgz does not call, no WebGPU conformance claim beyond what the suites below measure.

## Capability ceiling

The port implements the same API wgpu-native does, so by itself it gives desktop no hardware feature WebGPU lacks. Native-only features (push constants, binding arrays, multi-draw-indirect, mesh shaders, ray queries) are a question for wgz's API, not for the implementation behind it: wgpu-native already offers many through `wgpu.h`, and a native tier in `gpu.Feature` can expose them today. Any such feature a shader touches also needs a shader-variant policy, because one WGSL source must still compile in the browser.

What the port adds on top: shaders are validated at build time and the call patterns are wgz's own, so a release build can drop most of wgpu's runtime validation and state tracking; and owning the implementation leaves room for extensions wgpu does not have, lowered straight to Vulkan.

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
- Output comparison is `acid.compareTile`, one comparator with a per-tile tolerance (zero where output must be bitwise-equal; a stated reason wherever implementations legitimately differ).
- The acid scenes (`src/acid.zig`: core, blend, formats; references in `src/acid/ref`, from wgpu-native on lavapipe) already run on every existing target; the port is one more. A disagreement is investigated, not re-baselined.

## First milestone

The `web-coverage` subset on Vulkan, with build-time SPIR-V, passing `zig build test` with a build option selecting the port, plus the core acid scene matching wgpu-native on lavapipe.

Met on 2026-12-05 (01M6SABBV), at `51a4dbd`:

- `zig build test -Dgpu-impl=port` on lavapipe: 664 passed, 0 failed, 0 listed in `src/port/skips.zig` (empty), 8 skipped by the tests themselves (`error.SkipZigTest`, platform guards). The standalone port unit run: 573 passed.
- `zig build test-windows -Dgpu-impl=port` on the Intel Arc 140T (Vulkan): 484 passed, 0 failed, 0 listed, 11 self-skipped.
- Every tile of the core, blend and formats scenes is within tolerance on both, against the references rendered by wgpu-native on lavapipe. `Tol` is `max_diff/max_outliers`; measured is the largest channel difference in the tile (outliers over tolerance were 0 everywhere).

| Tile | Tol | lavapipe | Arc |
|---|---|---|---|
| core: clear, buffer_to_texture, write_texture, compute, reversed_z, stencil, scissor | 0/0 | 0 | 0 |
| core: msaa | 1/0 | 0 | 0 |
| blend: additive, min, max | 0/0 | 0 | 0 |
| blend: alpha | 1/0 | 0 | 1 |
| blend: premultiplied, multiply, subtract, reverse_subtract | 1/0 | 0 | 0 |
| formats: r8unorm, rgba16float, r32float_load, address_modes, mip_levels | 0/0 | 0 | 0 |
| formats: rgba8_srgb, rgb10a2unorm, linear | 1/0 | 0 | 1 |

The port on lavapipe is bitwise equal to the references in all 24 tiles; the Arc differs by 1 only in tiles whose tolerance already allows it. The run measures this with a throwaway per-tile print in `src/acid_tests.zig` (not committed: a passing tile logs no numbers), reading `acid.compareTile` for each tile.

## Size

ReleaseSmall Win32 demo (`src/demo_win32.zig`) built on 2026-12-05 for x86_64-windows-gnu, Zig 0.17.1, wgz at `51a4dbd`:

```
zig build demo-win32 -Doptimize=ReleaseSmall -Dgpu-impl=port -- 3
zig build demo-win32 -Doptimize=ReleaseSmall -Dgpu-impl=wgpu_native -- 3
```

The exe is `wgz_demo_win32.exe` under the cache's `o/<hash>/` (`--cache-dir` picks where). Both exes carry no debug sections and no `.pdb` is emitted, so the sizes are the stripped ones.

| | wgz_demo_win32.exe | Other files shipped | Total |
|---|---|---|---|
| wgpu-native (static lib linked in) | 11,052,032 B | none | 11,052,032 B |
| port (Vulkan) | 798,208 B | none (`vulkan-1.dll` is the system's) | 798,208 B |

- The port is 7.2% of the wgpu-native size, a 13.8x reduction. wgpu-native has `.text` 7.9 MB and `.rdata` 2.8 MB; the port's are 0.41 MB and 0.31 MB.
- Shader blobs: the demo only clears, so it reaches no shader and embeds none (wgpu-native's 5 SPIR-V magic hits are its own internals). For a consumer that does draw, the SPIR-V for all 19 shaders of wgz's own acid and test set is about 26 KB (6,463 words in the generated `shaders.zig`), so the claim holds with a realistic shader set counted.
- Both demos ran for 3 s through Windows interop on the Arc 140T (the port on Vulkan) and surfaced the same adapter: 88 frames on the port, 92 on wgpu-native, with the initial configure and three resizes handled by each.

