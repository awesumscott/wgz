# wgz

Generic GPU/platform layer for Zig on the standard `webgpu.h`. It knows nothing about maps or A2.

- **Native:** links a pinned wgpu-native release (D3D12, Vulkan, Metal).
- **Web:** freestanding wasm32 with a hand-written JS shim covering only the WebGPU calls wgz uses. There's no emscripten; the shim follows the same `webgpu.h` revision as the pinned wgpu-native.
- **Surfaces:** Win32 child HWND (with WM_POINTER input), web canvas, and later X11, CAMetalLayer and ANativeWindow.
- **Frame loop:** a render thread on desktop and `requestAnimationFrame` on web. Hosts feed it through a thread-safe command queue.
- **Floating origin:** draw items keep f64 origins, and f32 is produced only at upload, as item origin − camera origin.
- **Shaders:** WGSL only.

## Pins

- **Zig** 0.16.0 (`minimum_zig_version`).
- **wgpu-native** v29.0.1.1, fetched through lazy `build.zig.zon` dependencies (release zips, url + hash, one per target); no binaries are committed.
- **Windows:** the static GNU build (`wgpu-windows-x86_64-gnu-release`, `libwgpu_native.a`), not the MSVC DLL. It links cleanly under Zig's default windows-gnu target (plus Zig's bundled libunwind and a handful of system import libs), yields a single self-contained exe with no `wgpu_native.dll` to ship, and avoids needing an MSVC import lib.
- **Linux:** `libwgpu_native.a` plus bundled libunwind and libc.
- **wasm32-freestanding:** only `webgpu.h` is taken from the Linux package, translated by the build; the calls stay unresolved externs, i.e. wasm imports for the JS shim. A stub `math.h` (`src/c/wasm_include`) stands in for libc.

## Build

All zig commands in this repo on `/mnt/c` need `ZIG_LOCAL_CACHE_DIR` outside the tree (e.g. `$HOME/.cache/zig-local/wgz`). Fetched packages unpack into the gitignored `zig-pkg/`.

- `zig build test`: host tests.
- `zig build wasm`: compile the wasm32-freestanding side.
- Dependents: `.wgz = .{ .path = "../wgz" }`, then `b.dependency("wgz", .{ .target = t, .optimize = o }).module("wgz")`. Its `c` import is the raw translated `webgpu.h`.

Its first consumer is [mapper](../mapper). Embedded in A2; design context is [map-and-sync.md](../../docs/design/map-and-sync.md), and work is tracked in A2's tracker.
