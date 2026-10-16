# wgz

Generic GPU/platform layer for Zig on the standard `webgpu.h`. It knows nothing about maps or A2.

- **Native:** links a pinned wgpu-native release (D3D12, Vulkan, Metal).
- **Web:** freestanding wasm32 with a hand-written JS shim covering only the WebGPU calls wgz uses. There's no emscripten; the shim follows the same `webgpu.h` revision as the pinned wgpu-native.
- **Surfaces:** Win32 child HWND (with WM_POINTER, keyboard, text and focus input), web canvas (pointer, keyboard, text, focus), and later X11, CAMetalLayer and ANativeWindow.
- **Frame loop:** a render thread on desktop and `requestAnimationFrame` on web. Hosts feed it through a thread-safe command queue.
- **Floating origin:** draw items keep f64 origins, and f32 is produced only at upload, as item origin − camera origin.
- **Shaders:** WGSL only.

Out of scope, by ruling (2026-10-15, guitar-tutor proposal): font atlases and text layout ([sdffont](../sdffont), std-only, no GPU), 2D batching and other drawing layers, audio, file dialogs and other host-shell services, and UI-framework hosting glue (e.g. Uno's native-element wrappers). wgz owns only what needs the GPU or a platform window/input path; anything a consumer can build on top without touching those stays in the consumer until a second one needs it.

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
- `zig build demo-win32 -- [seconds] [--inject]`: opens a Win32 window with a wgz child surface on the frame loop, resizes it, and logs pointer, key, text and focus events. `--inject` drives it with synthetic touch, mouse and keyboard input (scan-code keys and Unicode packets, with text input switched on and off).
- `zig build wasm`: compile the wasm32-freestanding side.
- `zig build web-demo`: builds the browser demo into `zig-out/web-demo/` (`index.html`, `demo.wasm`, `wgz.js`, `wgz_enums.js`). Serve that directory with `python3 -m http.server` and open `http://localhost:8000/` (WebGPU needs a secure context; localhost qualifies).
- `zig build web-coverage`: builds a wasm that imports every `wgpu*` function wgz can call and checks, via `web/check_imports.py` (python3), that `web/wgz.js` defines each with the right arity. `web-demo` runs it too.
- `zig build web-test`: runs the JS shim's Node tests (`node --test web/test/` through `web/run_tests.mjs`, no npm dependencies); it first prints the `input.Key` names (`tools/key_names.zig`) so a test can check them against the shim's key table. Plain `node --test web/test/` skips that one test.
- `zig build coverage -Dcoverage-out=<dir>`: the Debug tests under kcov; `tools/coverage.sh [--check|--update [--force]]` drives it and ratchets `coverage-baseline.json`.
- Dependents: a `.path` dependency on this checkout (or a vendored copy), then `b.dependency("wgz", .{ .target = t, .optimize = o }).module("wgz")`. Only the dependent's target package is fetched; the dev steps above exist only when wgz is the root package.

## API

`wgz.gpu` is the thin API (handles with explicit `deinit`, Zig enums/flags whose values come from the translated header, extern descriptor-entry structs with comptime layout checks); `wgz.c` is the raw translated `webgpu.h` (+ `wgpu.h` on native). `wgz.headless` (native only) is a surface-less device with error capture and buffer/texture readback, used by the tests. `wgz.gpu.fault` (test builds only) makes the Nth wrapper creation fail as a null handle would, stalls blocking requests into their timeouts, fails thread spawns, and counts live handles, so dependents can sweep GPU-failure paths and catch leaks or double releases.

- Blocking helpers (`Instance.requestAdapter`, `Adapter.requestDevice`, `Buffer.mapBlocking`, `Device.poll`) are native-only; wasm uses async paths through the shim.
- Depth and stencil are typed: `DepthStencilState` (with `StencilFaceState`, `CompareFunction`, `StencilOperation`) goes in `RenderPipelineDescriptor.depth_stencil`, `RenderPassDepthStencilAttachment` in `RenderPassDescriptor.depth_stencil`; the defaults make an unused stencil correct. A depth-only format (`depth32_float`, `depth16_unorm`, `depth24_plus`) must leave the stencil load/store ops undefined or validation fails, so the attachment's stencil ops are `null` by default and an aspect marked read-only has its ops passed undefined. Reversed Z is `depth_clear_value = 0` with `depth_compare = .greater`.
- `r8` storage textures need the `texture_formats_tier1` feature; that test skips where the adapter lacks it (lavapipe and the Intel Arc D3D12 adapter both lack it).

`wgz.surface` is the presentable surface (configure, acquire, present). `wgz.win32` (Windows only) holds `ChildWindow`, a wgz-owned child HWND of a host parent that forwards WM_POINTER input and size/DPI changes into a thread-safe `wgz.input.InputQueue`; the queue's `InputEvent` is `pointer`, `metrics`, `key`, `text` or `focus`. `wgz.frame_loop` runs the render thread: hosts `post` commands, `resize`, and `pollEvent`, and the thread acquires, calls `on_frame` and presents. With `Options.on_tick` the loop is idle-gated, and a frame owed after a wake is eventually presented: a tick answer of `.render` (or a reconfigure) owes a frame until one is presented, a timed-out, outdated or lost acquire (or a failed texture view) is retried with a 1 to 16 ms backoff and `Tick.forced` set, and a wake arriving while the loop is deciding to idle is latched, never lost. Create and pump the window on one thread; render on the loop's thread.

Keyboard and text input, both backends (`wgz.input` types, `InputEvent.key`/`.text`/`.focus`; web: `web.Event`):

- `key` (`KeyEvent`: `key`, `phase`, `repeat`, `mods`, `time_ms`) arrives whenever the surface has keyboard focus. `Key` is the physical position, named after the DOM `KeyboardEvent.code` values (`.a`, `.digit0`, `.bracket_left`, `.numpad_enter`, ...), so it does not change with the keyboard layout; typed characters come only from `text`. `mods` is the state after the event (pressing Shift reports `shift`); on Windows AltGr arrives as `ctrl` + `alt`. Losing focus first delivers an `up` for every key still down, so after `focus == false` no key is down.
- `text` is one committed Unicode codepoint (typed characters, paste, IME results, surrogate pairs combined) and never a control character (below 0x20, 0x7F, 0x80-0x9F). It arrives only while text input is on: `ChildWindow.setTextInput(enabled, rect)` / `web.setTextInput(enabled, rect)`, where `rect` (`input.Rect`) is the caret box in physical pixels; call it again when the caret moves. Off by default.
- `setTextInput` may be called from any thread. On Windows the on/off state gates `text` immediately, and the IME part (attaching or detaching the IME, placing its composition and candidate windows at `rect`) is applied by the window thread through a posted message, so it takes effect when that thread next pumps.
- Windows: keys come from the lParam scan code and extended flag (not the virtual key), so layouts do not matter; auto-repeat is lParam bit 30; modifiers are read with `GetKeyState` at message time; the fake Shift Windows wraps around extended keys is dropped; `WM_SYSKEY*` is still passed to `DefWindowProc` (Alt+F4, system menu). The pump must call `TranslateMessage` (`HostWindow.pump` does). Keyboard handling on Windows is opt-in with `ChildOptions.keyboard` (default `false`, for hosts such as Uno or WinUI that own the keyboard): when off, the window never takes focus or touches the IME, key, char and focus messages get plain `DefWindowProc` handling, no key/text/focus events are produced and `setTextInput` does nothing. When on, a `ChildWindow` takes keyboard focus when a pointer goes down on it, and `HostWindow` forwards its own focus to a child that has it on.

## Web host

`web/wgz.js` (ES module, no dependencies) plus `src/web/web.zig` (`wgz.web`).

- JS acquires adapter and device, configures the canvas context, then instantiates the wasm and calls `wgz_web_start`; JS drives `requestAnimationFrame` into `wgz_web_frame(ms)`. An app root declares `pub fn init(host: web.Host) !void` and `pub fn frame(time_ms: f64) void`, calls `web.exportApp(@This())`, and sets `std_options = web.std_options` and `panic = web.panic` (std.log's default sink does not build for freestanding).
- The shim keeps a ref-counted handle table (wasm pointer value = table index, 0 = null). Struct layouts come from the wasm itself (`wgz_layout_ptr/len`, generated at comptime from the translated header), so offsets are never hard-coded. By-value structs arrive as pointers, `u64` as BigInt, callbacks through the exported function table, scratch memory through `wgz_alloc`/`wgz_free`.
- Apps can supply their own wasm imports: `start({ canvas, wasm, imports: (ctx) => ({ my_fn(ptr, len) { /* ctx.memory() */ } }) })` merges them into `env` (a name clashing with a wgz import throws). `ctx.memory()` / `ctx.instance()` work from inside those functions, including during `init`; `start` also returns `instance` and `memory`.
- `web/wgz_enums.js` is generated from `webgpu.h` (`python3 web/gen_enums.py <webgpu.h>`); regenerate when the wgpu-native pin changes.
- Input: pointer events (id, type, button, buttons, pressure, physical canvas px), wheel, canvas resizes (CSS size or devicePixelRatio), and the keyboard events below arrive through `web.nextEvent()`.
- Keyboard is opt-in: `start({ keyboard: true })`. Without it (the default) the page behaves as before keyboard support: no `tabindex`, no textarea, no key or focus listeners, no `preventDefault`, and `web.setTextInput` does nothing. Off by default because the shim is often embedded in a UI framework that owns the keyboard, and a surface that grabs focus on click would steal it. With it on, `start` gives the canvas a `tabindex` (unless it has one) and forwards `keydown`/`keyup` as `.key` events: the physical key from `e.code` through the table `KEY_CODES` in `wgz.js` (checked against `input.Key` by `zig build web-test`), modifiers from `shiftKey/ctrlKey/altKey/metaKey` and the CapsLock state, `repeat` from `e.repeat`. Keys the page would act on (Space, arrows, Tab, Backspace, Page Up/Down, Home/End, F1-F12 except F5 and F12) are `preventDefault`ed, but never with Ctrl or Meta held, so browser shortcuts survive.
- Text: a hidden `<textarea>` that `start` inserts after the canvas (off screen, focusable). `web.setTextInput(true, rect)` moves it to the caret box (`rect` in physical canvas px, mapped through the canvas's client rect, so the browser's IME popup appears there) and focuses it; `false` empties it and hands focus back to the canvas. Committed text (typing, paste, IME results via `compositionend`) is split into codepoints and arrives as `.text` events; composition in progress delivers nothing, control characters are dropped, and the textarea is cleared after each commit. Key events keep flowing while the textarea has focus, and a click on the canvas while text input is on returns focus to the textarea.
- Focus: focus entering or leaving the canvas+textarea pair is a `.focus` event; moving focus between the two is not. Keys still down when focus is lost get a `.key` event with phase `up` first, so after `focus == false` no key is down.
- `stop()` removes the listeners and the textarea, and restores the canvas's `tabindex` and outline if `start` added them.
- iOS/iPadOS Safari raises the soft keyboard only when focus moves to the textarea inside a user gesture, so `web.setTextInput(true, ..)` called from a frame after a tap does not open it there. The canvas-to-textarea handoff on focus does happen inside the gesture when text input is already on. Desktop browsers are unaffected.
- Mapped ranges are staged copies in wasm memory (copied back on `unmap` for write maps).

Consumers: A2's map renderer (mapper, a2map), which vendors a copy under `native/wgz`, and guitar-tutor. Work is tracked in `.tracker/` (`trk`), projected to `docs/TODO.md`.
