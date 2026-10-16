# wgz

Generic GPU/platform layer for Zig on the standard `webgpu.h`. It knows nothing about maps or A2.

- **Native:** links a pinned wgpu-native release (D3D12, Vulkan, Metal).
- **Web:** freestanding wasm32 with a hand-written JS shim covering only the WebGPU calls wgz uses. There's no emscripten; the shim follows the same `webgpu.h` revision as the pinned wgpu-native.
- **Surfaces:** Win32 child HWND (with WM_POINTER input), web canvas, and later X11, CAMetalLayer and ANativeWindow.
- **Frame loop:** a render thread on desktop and `requestAnimationFrame` on web. Hosts feed it through a thread-safe command queue.
- **Floating origin:** draw items keep f64 origins, and f32 is produced only at upload, as item origin − camera origin.
- **Shaders:** WGSL only.

## Pins

- **Zig** 0.17.0 (`minimum_zig_version`).
- **wgpu-native** v29.0.1.1, fetched through lazy `build.zig.zon` dependencies (release zips, url + hash, one per target) and the C headers are translated by the `translate_c` package (git dependency, pinned by hash); no binaries are committed.
- **Windows:** the static GNU build (`wgpu-windows-x86_64-gnu-release`, `libwgpu_native.a`), not the MSVC DLL. It links cleanly under Zig's default windows-gnu target (plus Zig's bundled libunwind and a handful of system import libs), yields a single self-contained exe with no `wgpu_native.dll` to ship, and avoids needing an MSVC import lib.
- **Linux:** `libwgpu_native.a` plus bundled libunwind and libc.
- **wasm32-freestanding:** only `webgpu.h` is taken from the Linux package, translated by the build; the calls stay unresolved externs, i.e. wasm imports for the JS shim. A stub `math.h` (`src/c/wasm_include`) stands in for libc.

## Build

Fetched packages unpack into the gitignored `zig-pkg/`. A checkout on a Windows drive under WSL (`/mnt/c`) needs `ZIG_LOCAL_CACHE_DIR` outside the tree; an in-tree `.zig-cache` fails there with AccessDenied.

- `zig build test`: host tests. On Linux the headless harness requests the fallback adapter, so they run on lavapipe with no `VK_ICD_FILENAMES` needed.
- `zig build test-windows`: cross-compiles the tests for x86_64-windows-gnu and runs the `.exe` from WSL (Windows interop), on D3D12 and the real GPU. One extra test repeats a compute round trip on Vulkan.
- `zig build demo-win32 -- [seconds] [--inject]`: opens a Win32 window with a wgz child surface on the frame loop, resizes it, and logs pointer events. `--inject` drives it with synthetic touch and mouse input.
- `zig build wasm`: compile the wasm32-freestanding side.
- `zig build web-demo`: builds the browser demo into `zig-out/web-demo/` (`index.html`, `demo.wasm`, `wgz.js`, `wgz_enums.js`). Serve that directory with `python3 -m http.server` and open `http://localhost:8000/` (WebGPU needs a secure context; localhost qualifies).
- `zig build web-coverage`: builds a wasm that imports every `wgpu*` function wgz can call and checks, via `web/check_imports.py` (python3), that `web/wgz.js` defines each with the right arity. `web-demo` runs it too.
- `zig build web-test`: runs the JS shim's Node tests (`node --test web/test/`, no npm dependencies).
- `zig build coverage -Dcoverage-out=<dir>`: the Debug tests under kcov; `tools/coverage.sh [--check|--update [--force]]` drives it and ratchets `coverage-baseline.json`.
- Dependents: a `.path` dependency on this checkout (or a vendored copy), then `b.dependency("wgz", .{ .target = t, .optimize = o }).module("wgz")`. Only the dependent's target package is fetched; the dev steps above exist only when wgz is the root package.

## API

`wgz.gpu` is the thin API (handles with explicit `deinit`, Zig enums/flags whose values come from the translated header, extern descriptor-entry structs with comptime layout checks); `wgz.c` is the raw translated `webgpu.h` (+ `wgpu.h` on native). `wgz.headless` (native only) is a surface-less device with error capture and buffer/texture readback, used by the tests. `wgz.gpu.fault` (test builds only) makes the Nth wrapper creation fail as a null handle would, stalls blocking requests into their timeouts, fails thread spawns, and counts live handles, so dependents can sweep GPU-failure paths and catch leaks or double releases.

- Blocking helpers (`Instance.requestAdapter`, `Adapter.requestDevice`, `Buffer.mapBlocking`, `Device.poll`) are native-only; wasm uses async paths through the shim.
- `r8` storage textures need the `texture_formats_tier1` feature; that test skips where the adapter lacks it (lavapipe and the Intel Arc D3D12 adapter both lack it).

`wgz.surface` is the presentable surface (configure, acquire, present). `wgz.win32` (Windows only) holds `ChildWindow`, a wgz-owned child HWND of a host parent that forwards WM_POINTER input and size/DPI changes into a thread-safe `wgz.input.InputQueue`. `wgz.frame_loop` runs the render thread: hosts `post` commands, `resize`, and `pollEvent`, and the thread acquires, calls `on_frame` and presents. Create and pump the window on one thread; render on the loop's thread.

## Web host

`web/wgz.js` (ES module, no dependencies) plus `src/web/web.zig` (`wgz.web`).

- JS acquires adapter and device, configures the canvas context, then instantiates the wasm and calls `wgz_web_start`; JS drives `requestAnimationFrame` into `wgz_web_frame(ms)`. An app root declares `pub fn init(host: web.Host) !void` and `pub fn frame(time_ms: f64) void`, calls `web.exportApp(@This())`, and sets `std_options = web.std_options` and `panic = web.panic` (std.log's default sink does not build for freestanding).
- The shim keeps a ref-counted handle table (wasm pointer value = table index, 0 = null). Struct layouts come from the wasm itself (`wgz_layout_ptr/len`, generated at comptime from the translated header), so offsets are never hard-coded. By-value structs arrive as pointers, `u64` as BigInt, callbacks through the exported function table, scratch memory through `wgz_alloc`/`wgz_free`.
- Apps can supply their own wasm imports: `start({ canvas, wasm, imports: (ctx) => ({ my_fn(ptr, len) { /* ctx.memory() */ } }) })` merges them into `env` (a name clashing with a wgz import throws). `ctx.memory()` / `ctx.instance()` work from inside those functions, including during `init`; `start` also returns `instance` and `memory`.
- `web/wgz_enums.js` is generated from `webgpu.h` (`python3 web/gen_enums.py <webgpu.h>`); regenerate when the wgpu-native pin changes.
- Input: pointer events (id, type, button, buttons, pressure, physical canvas px) and canvas resizes (CSS size or devicePixelRatio) arrive through `web.nextEvent()`.
- Mapped ranges are staged copies in wasm memory (copied back on `unmap` for write maps).

Consumers: A2's map renderer (mapper, a2map), which vendors a copy under `native/wgz`, and guitar-tutor. Work is tracked in `.tracker/` (`trk`), projected to `docs/TODO.md`.
