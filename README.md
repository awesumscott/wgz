# wgz

Generic GPU/platform layer for Zig on the standard `webgpu.h`. It knows nothing about maps or A2.

- **Native:** links a pinned wgpu-native release (D3D12, Vulkan, Metal).
- **Web:** freestanding wasm32 with a hand-written JS shim covering only the WebGPU calls wgz uses. There's no emscripten; the shim follows the same `webgpu.h` revision as the pinned wgpu-native.
- **Surfaces:** Win32 child HWND (with WM_POINTER input), web canvas, and later X11, CAMetalLayer and ANativeWindow.
- **Frame loop:** a render thread on desktop and `requestAnimationFrame` on web. Hosts feed it through a thread-safe command queue.
- **Floating origin:** draw items keep f64 origins, and f32 is produced only at upload, as item origin − camera origin.
- **Shaders:** WGSL only.

Its first consumer is [mapper](../mapper). The design context is `/mnt/c/dev/csharp/sketches/DITest/docs/design/map-and-sync.md`. Work is tracked with `trk` (`trk next`).
