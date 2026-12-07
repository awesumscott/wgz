# Zig WebGPU port

A standalone Zig implementation of the `webgpu.h` subset wgz calls, selectable at build time beside the pinned wgpu-native. The first milestone is met and the size is measured (below).

Ruled 2026-12-06: the port becomes the default ("Becoming the default"; it is, on Windows and Linux, since D5), wgz may expose features beyond WebGPU per target (`native-features.md`), Vulkan is the first backend and D3D12 the second, on Windows (`d3d12-backend.md`), and there is no GL ("Backends").

## Why

- Size: measured below, 11.05 MB on wgpu-native against 0.80 MB on the port for the ReleaseSmall Win32 demo (1.03 MB with both Windows backends). The port carries only what wgz calls, the backends its target uses (`-Dgpu-backends`; on Windows both by default, `d3d12-backend.md`), and no shader compiler at runtime.
- Differential testing: the same wgz tests and selftests against two independent implementations; a disagreement is a bug in one, or wgz leaning on a wgpu quirk instead of the spec. Worth having even if the port never ships.
- One language to the driver: one debugger, Zig safety checks in Debug, no Rust unwinding across the C boundary, no 37-54 MB static archives.
- Built from source for any Zig target, with no binary downloads.
- Deeper fault injection (real allocation failure, device loss mid-submit, hung fences) than `gpu.fault`'s wrapper-level seam.
- Frame pacing, present latency and the poll model chosen for `frame_loop` rather than worked around.

## Scope

- The API surface is the import list `web-coverage` already maintains: the port is the native counterpart of `web/wgz.js`, and the same check covers it.
- Not a general WebGPU implementation: no functions wgz does not call, no WebGPU conformance claim beyond what the suites below measure.

## Capability ceiling

The port implements the same API wgpu-native does, so by itself it gives desktop no hardware feature WebGPU lacks. Lifting that ceiling is now a goal: `native-features.md` defines the tiers of `gpu.Feature`, how a consumer queries and degrades, the shader-variant policy and each feature's Vulkan lowering. Native-tier features exist only on the port; wgpu-native builds and the browser report none.

Shaders are validated at build time and the call patterns are wgz's own, so a release build drops most of wgpu's runtime validation and state tracking.

## Shaders: compiled at build time

Every consumer's WGSL is fixed at build time (`@embedFile`), so compiling it on the device is pure overhead. The port's WGSL front end (parse, validate) and SPIR-V emitter run as a build step; the binary carries SPIR-V blobs and no compiler. Web is unchanged: it hands the same WGSL to the browser, so consumers still write one shader.

- Validation errors move to build time on native while staying runtime on web; the WGSL front end should report them in the same terms the browser does, so one shader fails the same way in both places.
- Front-end coverage is the WGSL consumers actually write, extended on demand, with each construct tested against naga's and Tint's acceptance.
- The runtime path for shader text (`createShaderModule` with WGSL) is a build error in a port build, not a silent fallback, so nothing sneaks a compiler back in.

Borrowed from eeepc's render-lowering model ("fixed code, only data varies", the compiler on the build machine). Not borrowed: its no-shading-language stance; WGSL is required by the web target.

## Backends

Backends are selected at comptime per target and the rest is compiled out; wgpu-native ships all of them in every binary.

- Vulkan is the first backend, on Windows, Linux and Android: SPIR-V is a documented binary format a Zig emitter can produce directly, and Vulkan runs on lavapipe inside `zig build test` and on real GPUs.
- D3D12 is the second, on Windows (below).
- Metal (01M6SABMM) is held until the owner has a Mac.

### D3D12: built (ruled 2026-12-06, reversing 01M6SABMJ's "not built")

Design and slices: `d3d12-backend.md`.

- What decided it: WARP for VMs, RDP sessions and CI without a GPU; Windows on ARM driver maturity; GPUs whose last driver predates Vulkan 1.3; DXGI flip-model presentation (HDR, VRR, MPO); XAML `SwapChainPanel`, which takes only a DXGI composition swapchain; Xbox.
- The earlier ruling's two objections, answered:
  - The shader path is an own DXIL emitter from the same IR, with no DXC in any consumer's build. The validator hash is a published, keyless algorithm the emitter computes, so nothing needs `dxil.dll`, and DXC's validator checks the output in wgz's own dev steps as spirv-val does for SPIR-V.
  - `src/port` is first split into a backend-neutral core and backends, so D3D12 is a second encoding under one validation layer, not a second port. The Android Vulkan 1.1 path builds on the same split.
- Vulkan stays first on Windows. A Windows build carries both backends since D3D12 passed the whole suite (D3D12 B8), and `backend_type = .default` chooses per machine: Vulkan when the machine has an accepted Vulkan 1.3 device, else D3D12 on hardware, else WARP. The measurements that made Vulkan sufficient on the Arc stand: driver 1.4.356, 484 of 484 tests, every acid tile within tolerance, demo pacing equal to wgpu-native on D3D12 (88 frames against 92 in 3 s).
- Every native-tier feature has a D3D12 lowering or is reported absent there (`d3d12-backend.md`, "Native features on D3D12").
- `-Dgpu-impl=wgpu_native` on D3D12 stays as the oracle for the D3D12 legs, as it is for Vulkan.

### OpenGL / GLES: not built (decided 2026-12-06)

Hardware and driver facts here are from vendor and Mesa support lists, not measured.

- Where GL exists and neither Vulkan 1.3 nor D3D12 does:
  - Windows: nowhere. D3D12 is part of Windows 10 and later and WARP is always present, while a VM or RDP session without a GPU driver has only GL 1.1. D3D12 covers every such machine.
  - Linux: GPUs older than their Vulkan driver (Intel before Ivy Bridge, old nouveau and radeon), VMs on virgl, Raspberry Pi 3 and earlier. lavapipe runs the port on all of them in software, and it is the device `zig build test` already uses.
  - Android: see "Android" below. GLES is not what is missing there.
- GLES sits below WebGPU core, which every consumer uses:
  - ES 3.0 has no compute shaders, storage buffers, storage textures or indirect draws. mapper's viewshed and wgz's own suites need the first three.
  - ES 3.1 adds them with limits under WebGPU's: storage buffers may be zero in vertex and fragment stages, storage images are a short format list, and independent blend, base vertex and `sample_mask` output wait for 3.2 or extensions.
  - No ES version has a first instance without `EXT_base_instance` (mapper passes one on every tile draw), a 0..1 clip depth without `EXT_clip_control` (guitar-tutor's reversed Z loses its precision), or timestamp queries without `EXT_disjoint_timer_query`.
  - wgpu's GL backend publishes these as downlevel flags. wgz's API has none: core is everywhere.
- Cost: a GLSL ES text emitter from the IR, with the driver's GLSL compiler back in the runtime path and its errors on the device; a backend with a state cache, the emulations above and EGL, WGL and GLX glue; a context that is current on one thread, where wgz creates a device on one thread, renders on another and releases from either; and no validator standing where spirv-val does.
- Direction: the native tier moves wgz's capability up. A GL backend adds a tier below core, so every consumer would carry a third path for features that are unconditional today.
- wgpu-native has a GLES backend, so `-Dgpu-impl=wgpu_native` already reaches a GL-only device, within what that device can do. A port GL backend could add only the size there.
- Reopen if a consumer must ship a small binary to devices with GLES 3.1 and no Vulkan.

### WebGL2 fallback on the web: not built (ruled 2026-12-06: old browsers are not a goal)

wgz's web target calls the browser's WebGPU and `wgz.js` throws without `navigator.gpu`.

- Who lacks WebGPU by default (gpuweb implementation status, edited 2026-10-02; caniuse puts support at 88.5% of global usage):
  - Firefox on Linux and Android (Nightly or a pref only) and on Intel Macs;
  - Chrome on Linux outside Intel Gen12+ (since 144) and NVIDIA on Wayland (since 147), and on Windows arm64;
  - Chrome on Android below Android 12, and on Samsung Xclipse and other unlisted GPUs;
  - Safari before 26, so iOS 18 and older.
- WebGL2 is GLES 3.0: no compute, storage buffers or storage textures, and none of the per-version gaps listed above for ES 3.0. mapper's viewshed cannot run there at all; guitar-tutor's renderer could, without its `sample_mask` output.
- It cannot live in the JS glue alone, since the shaders are WGSL. It would be a GLSL ES 3.00 emitter from the front end at build time, a second shim (`wgz_gl.js`) answering the same imports over WebGL2 with a state cache and emulated bind groups, and a tier below core in `gpu`, with every consumer carrying a path for it.
- The gap closes without wgz: Chrome's Linux and Android lists grew through 2026 and Mozilla states Linux and Android for 2026.

### Android: Vulkan only, from Android 12, down to Vulkan 1.1

Android is a target (ruled 2026-12-06). A2 already builds `liba2map.so` for API 26 and runs on an API 35 emulator and a phone, on wgpu-native's Vulkan. The GPU path, its floor and the Vulkan 1.1 slices are in `android.md`; in short:

- No GLES backend. 7.4% of handhelds have no Vulkan (Android's dashboard, 28 days to 2025-11-24); Google states GLES is no longer under feature development and is moving it onto ANGLE over Vulkan; and the reasons under "OpenGL / GLES" hold on mobile as they do on desktop.
- The port's floor on Android is Android 12 (API 31): Chrome ships WebGPU on Vulkan only from Android 12 and blocks the Vulkan drivers of Android 11 and older.
- The port needs a Vulkan 1.1 path there: 62% of handhelds report 1.1 and 26% report 1.3, and one APK cannot pick an implementation per device.
- With that path complete and run on the emulator (G6), Android's default is the port too ("Becoming the default"); an app for devices below Android 12 asks for wgpu-native.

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

With D3D12 (D3D12 B8, 2026-12-07, same toolchain), the three backend sets of the port's ReleaseSmall demo, each run for 1 s on the Arc:

```
zig build demo-win32 -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall -Dgpu-backends=<set> -- 1
```

`-Dtarget` is there because `-Dgpu-backends` also configures the host's `wgz` module, and `d3d12` is a configure error for a Linux one.

| `-Dgpu-backends` | wgz_demo_win32.exe | Adapter it ran on |
|---|---|---|
| `vulkan` | 826,368 B | the Arc, Vulkan |
| `d3d12` | 797,696 B | the Arc, D3D12 |
| `vulkan,d3d12` (the Windows default) | 1,027,584 B | the Arc, Vulkan (chosen per machine) |

- Each backend alone is about the same size; the two together add 201,216 B (24%) to Vulkan alone, and stay 9.3% of the wgpu-native exe. The demo clears only, so it embeds no shader of either format.
- Vulkan alone grew 28,160 B (3.5%) since the first milestone, with the native features and the backend split.

## Becoming the default (ruled 2026-12-06)

Order: wgz prepares with the default unchanged; guitar-tutor, which depends on this checkout by path and so breaks at the flip commit, migrates and passes with `-Dgpu-impl=port`; the default flips; A2 follows at its next `sync-vendored.sh wgz`.

Done through the flip (D1 to D5): `GpuImpl.default` is `port` on Windows and Linux, and guitar-tutor runs on both implementations. Android followed with G6 (`android.md`): `port` there too. A2 (D6) remains; it builds for API 26, below the port's Android floor, so its Android build asks for `-Dgpu-impl=wgpu_native`.

### wgz

- Default per target: an unset `-Dgpu-impl` is `port` on Windows, Linux and Android (any arch; arm64 Linux and Windows have no wgpu-native package at all); any other OS (macOS until a Metal backend) is a configure error saying it has no supported implementation yet. wgz pins wgpu-native for x86_64 Linux, x86_64 Windows (gnu) and Android (aarch64, x86_64) only; for any other target `-Dgpu-impl=wgpu_native` is a configure error and the dev steps leave the wgpu-native oracle legs out of `test` (each such step fails naming the missing package). `gpuImplOption` returns `?GpuImpl` and `createWgz` resolves it against its target. `-Dshader-format=auto` follows: `spirv` wherever the port is.
- wgpu-native stays, opt-in, as two things:
  - the oracle of wgz's own gate: the acid references, the naga tool, `spirv-native-test`, its coverage legs, and `test-windows -Dgpu-impl=wgpu_native` on D3D12;
  - the build for machines the port does not serve: Windows without a Vulkan 1.3 driver, Android below 12. It offers the web tier only.
- Dev steps: each step that needs one implementation already builds it explicitly, so the flip changes only which one the bare module is.
  - `test`'s main run is the port suite (with the port runner); the wgpu-native WGSL suite becomes its `native-test` leg, beside `spirv-native-test` and `port-unit`. `port-test` stays as a name for the main run.
  - `acid-baseline` builds its own wgpu-native module (it refuses anything else).
  - `test-windows` runs the port once per leg: Vulkan on the GPU, D3D12 on the GPU, D3D12 on WARP and the differential leg (since D3D12 B8); wgpu-native's D3D12 run, `-Dgpu-impl=wgpu_native`, stays the oracle. A slice's gate keeps both.
  - The coverage legs are explicit and do not change; the baseline must not move.
- wasm takes `webgpu.h` from the `webgpu_headers` source package instead of the wgpu-native Linux zip (measured byte-identical), so no default build for Windows, Linux or the web downloads a wgpu-native binary (Android's default still does). `gpu.Impl` gains `browser`, which wasm reports (today it says `wgpu_native`).
- Package contents: `shaderModule` in `spirv` format compiles `tools/wgsl_compile.zig`, which neither `build.zig.zon`'s `.paths` nor A2's `sync-vendored.sh` list carries, so a vendored port build has no shader compiler. `web/` and `tools/check_imports.zig`, which dependents read, are missing from `.paths` too. The compile tool moves to `src/build/`, and `.paths` gains `web` and `tools/check_imports.zig`; a test builds `tests/shader_consumer` against a copy holding only the tracked files of `.paths` and runs its `web-check` there (the shim installed and `check_imports` run through the dependency). That copy passes no `-Dgpu-impl` and has a global cache and package directory of its own, and the test fails if a wgpu-native release was fetched.
- Options: a dependent passes `depArgs(b, target, optimize)` to every wgz dependency. It declares the `Options` (`-Dgpu-impl`, `-Dport-validation`, `-Dshader-format`, `-Dandroid-ndk`) once per builder and forwards them all, so consumers keep no list of wgz options and a new one (`-Dgpu-backends`, `d3d12-backend.md`) reaches them unedited. A bare `zig build test` runs `tests/shader_consumer` on the other implementation than its own (wgpu-native with WGSL beside a port main run).
- Runtime needs: the system Vulkan loader and a 1.3 driver; nothing is shipped. Without them `requestAdapter` returns `Unavailable`, which the consumer reports.
- `-Dport-validation` is off in ReleaseFast and ReleaseSmall, so a consumer test that asserts a validation error checks `gpu.validates`.
- Text that states the old default: README (the Native bullet, Pins, `-Dgpu-impl`, `test-windows`, the acid and r8 notes), CLAUDE.md (`test-windows`), `build.zig`'s header and option help, `gpu.zig`'s `impl` and `default_backend` comments.

### Android

The port has only been compiled for Android (`port-link`). A2 builds for API 26, whose baseline is Vulkan 1.1, and the port needs 1.3. A `test-android` step pushes the test exe to a running emulator (x86_64) or an attached device (arm64) with `adb` and runs it there. Android's default becomes `port` when the Vulkan 1.1 path of `android.md` has landed and the emulator and the owner's phone both pass.

### guitar-tutor

- `renderer.zig:186` and `render.zig:251` pass `.code = .{ .wgsl = … }`, and `ShaderCode` has no `wgsl` field in a `spirv` build. It needs the shader set of `spirv-emitter.md` ("Consumer migrations") and one `wgz_build.shaderModule` per wgz module its build makes (host, Windows, ReleaseFast, wasm).
- `host_win32.zig:97` requests `.backend_type = .d3d12`, which the port answers `Unavailable` until its D3D12 backend lands (`d3d12-backend.md`; then `.d3d12` pins that backend): use `gpu.default_backend`, which follows the build (Vulkan on the port until then, a per-machine choice after).
- `engine/build.zig` does not forward `gpu-impl`; forwarding it keeps `-Dgpu-impl=wgpu_native` as its differential run.
- Done when its `test`, `test-windows`, `render` and `demo-win32 -- --shot` pass on both implementations. Its comments and step descriptions say D3D12.

### A2

A2 vendors `74c472e`, 330 commits back, from before `gpu.ShaderCode`, so its next sync needs the first item whatever the default is.

- The 13 `createShaderModule(.{ .wgsl = … })` sites in mapper move to the shader set of `spirv-emitter.md` ("Consumer migrations").
- `a2map/src/host_win32.zig:102` requests `.d3d12`, `Unavailable` on the port until its D3D12 backend lands: use `gpu.default_backend`.
- Goldens are keyed by backend family (`testdata/golden/{d3d12,lavapipe}`). The port on Windows is family `vulkan`, which has no set and which Android would share; A2 names a family for Vulkan on Windows and renders its set. The lavapipe set is compared again, not re-rendered: a difference is investigated.
- mapper and a2map both depend on wgz and must forward the same options, or the two get different wgz modules: both pass `depArgs`.
- Android: a2map's `android` step gets wgpu-native by the per-target default, so nothing changes there yet.
- Shipping: `a2map.dll` links wgpu-native statically, so no DLL leaves the package; the DLL loses about 10 MB and needs the GPU driver's `vulkan-1.dll`.
- The map is a child HWND of the Uno window. wgz's surface tests cover a Vulkan swapchain on a child HWND on the Arc; A2 checks it under Uno's composition with its desktop screenshot run.
- `ARCHITECTURE.md` (PIX and RenderDoc name D3D12) and `a2map/README.md` ("wgpu-native linked statically").

### prism

Already requests `gpu.default_backend` and forwards `-Dgpu-impl`, and creates no shader module. Only its option help text names the old default.

### Web

Unaffected: a wasm build ignores `-Dgpu-impl`, always takes WGSL text, and its calls are imports the JS shim answers with the browser's WebGPU. The header source above is the one change, and it changes no byte of the header.

