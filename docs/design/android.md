# Android

Android is a target (ruled 2026-12-06). Today wgz has an `ANativeWindow` surface (`Surface.fromAndroidNativeWindow`) and a logcat sink, and A2 hosts the rest itself inside a .NET app: wgpu-native on Vulkan, its own surface-loss handling, touch pushed in from managed code. wgz has no Android window, input, packaging or device test.

## GPU path

Vulkan only, on Android 12 (API 31) and later, down to Vulkan 1.1.

- Coverage (Android's distribution dashboard, 28 days to 2025-11-24, handhelds): no Vulkan 7.4%, Vulkan 1.1 62%, Vulkan 1.3 26%. Devices that launch with Android 13 or later are expected to have 1.3.
- No GLES backend.
  - The devices it would add are the 7.4% without Vulkan. On the others it would be a second backend for drivers that have a first.
  - Google's own direction: GLES "is no longer under active feature development", ANGLE over Vulkan is an optional GLES driver from Android 15 and is to become the system one, and Unity and Unreal default to Vulkan.
  - Chrome's GLES path for WebGPU is an experimental compatibility mode, below core, which is the tier wgz does not have (`zig-webgpu-port.md`, "OpenGL / GLES").
- Driver quality sets the OS floor, not the backend. Chrome ships WebGPU on Vulkan for Arm, Qualcomm and Intel GPUs only from Android 12, and for Imagination from Android 16; its blocklist refuses Vulkan on Android 11 and older. That is the largest body of testing against these drivers there is, so the port takes the same line: on Android its `requestAdapter` answers `Unavailable` below API 31 and for an Imagination GPU below API 36. Dawn's baseline beyond that (Vulkan 1.1, `fragmentStoresAndAtomics`, `fullDrawIndexUint32`, 256 array layers) is within what the port's adapter check already demands.
- Vulkan 1.1 is needed because of the 62%, and because one APK holds one implementation: a port that needs 1.3 would turn away most Android 12 devices that wgpu-native runs.
- A consumer that must run below Android 12 builds with `-Dgpu-impl=wgpu_native`, as A2 does now at API 26.
- Measured devices (`test-android`, `adb shell cmd gpu vkjson`). The owner's phone is not measured: none was attached (2026-12-07).
  - `a2-api35` emulator (API 35, `sdk_gphone64_x86_64`, ABIs `x86_64,arm64-v8a`, `-gpu host`): one device, the host's Intel Arc 140T through gfxstream, driver "Intel Corporation" 101.8974. Instance and device `apiVersion` 1.3.0, conformance 1.4.0.
  - Its features: every Vulkan 1.0 feature Dawn's baseline needs, `textureCompressionBC`, `ETC2` and `ASTC_LDR`, no `shaderFloat64`, no sparse; 1.2's `timelineSemaphore`, `bufferDeviceAddress`, `descriptorIndexing`, `drawIndirectCount`, `scalarBlockLayout`, `vulkanMemoryModel`, `shaderFloat16`, `shaderInt8`; 1.3's `dynamicRendering`, `synchronization2`, `maintenance4`, `shaderDemoteToHelperInvocation`, `shaderZeroInitializeWorkgroupMemory`, `subgroupSizeControl`, `robustImageAccess`. Device extensions include `VK_KHR_swapchain`, `VK_ANDROID_external_memory_android_hardware_buffer` and `VK_EXT_swapchain_maintenance1`; the instance has `VK_KHR_android_surface`.
  - The suite there: wgpu-native (the default) 380 passed, 13 skipped, 0 failed on x86_64, and the same on the arm64 exe under the image's ARM translation. The port (`-Dgpu-impl=port`) takes the 1.3 path and passes too: 385 passed, 8 skipped themselves, 0 failed. So the emulator is a 1.3 device and says nothing about the 1.1 path; G6 needs a 1.1 image or device.
  - Its shader compiler is the host Arc's, so the Arc's departures in `spirv_exec_tests.zig` (`naga_results`) are keyed by vendor, not OS: it folds the NaN test before a float-to-integer conversion on both implementations, and answers NaN != NaN true whichever comparison naga writes (lavapipe's departure there is keyed to Mesa).

### Vulkan 1.1 path

One fallback path that uses no extension, chosen per device at `requestDevice`; a 1.3 device keeps today's path. The pure cores (`state.zig`, `alloc.zig`, the encoder) do not change.

- G1, measure and accept. `test-android` (below) runs the suite on the emulator and the phone and records each `apiVersion` and feature set here (the emulator's is above; the phone's is still to take). The adapter accepts 1.1 with the features above; the API-level and vendor floor; the fake driver takes a version and refuses 1.2 and 1.3 calls on a 1.1 device. Depends on T1.
  - As built: the loader needs 1.1, and a device is read without a structure of a later Vulkan than its own (below 1.2 no driver name and one-sample integer targets, below 1.3 `maxBufferSize` is the largest heap). `vulkan/adapter.zig`'s `refusal` gives the reason a device is refused, which `requestAdapter`'s `Unavailable` names; below 1.3 it is what the 1.1 path still lacks (`Fallback`, `fallback_built`), so a 1.1 device is refused until G2 to G5 land, and the tests show acceptance with every piece marked built. The path has a fifth piece besides G2 to G5: Vulkan 1.1 has no `uniformBufferStandardLayout`, so uniform buffers must be emitted in the extended layout (a `mat2x2<f32>` column is 8 bytes apart in WGSL, 16 there).
- G2, render passes. `VkRenderPass` and `VkFramebuffer` objects in place of dynamic rendering: a cache keyed by attachment formats, sample count and load and store ops, framebuffers keyed by their views and freed with them, pipelines created against a compatible pass. Tests: the fake's pass log is the same for both paths on every pass test; cache hits and eviction; a view destroyed in flight.
- G3, fences. A fence per submission in place of the timeline semaphore: `retire` polls fences in order, `poll(wait)` waits on the newest, the hang timeout stays. Tests: the event and fault suites (`hangAfterSubmit`, loss mid-submit) on both paths.
  - As built: `vulkan/fences.zig`. A submission is a `vkQueueSubmit` (its waits at `ALL_COMMANDS`) with a fence; `completed` reads the fences oldest first, and a fence is reset and reused once its serial is finished and no wait is inside `vkWaitForFences`. A wait for a serial not submitted yet (the hang fault's) waits for the newest fence and answers `Timeout`. The fences have a lock of their own, since `wait` runs under no core lock. A fence is only read while its submission runs, so a loss with nothing in flight is found at the next submission rather than the next poll. Test builds take the path on any device with `WGZ_VK_FORCE_1_1=1` (or `vulkan/device.zig`'s `force_fallback`); the serial, loss and fault tests run on both paths against the fake.
- G4, the first synchronization API. `vkCmdPipelineBarrier` and `vkQueueSubmit` with the stage and access masks mapped from the ones `state.zig` computes. Tests: the fake's hazard model judges both encodings by one rule set and every barrier test passes on both.
- G5, shaders and limits. Without `shaderDemoteToHelperInvocation` the emitter's `discard` is `OpKill`, with the tile that shows the derivative difference given a stated tolerance; workgroup variables are zeroed by emitted code; `maxBufferSize` comes from the heap size without `maintenance4`. The build emits both module variants only for Android targets.
- G6, the whole suite on the 1.1 path: on lavapipe with the port told to take it (`WGZ_VK_FORCE_1_1`, test builds only, so `zig build test` and the coverage run include the path), and on a 1.1 device or emulator image through `test-android`. Android's default becomes `port`.

### Mobile and the feature tiers

`native-features.md` needs no mobile tier: features are asked of the device, so a phone reports fewer.

- Core is met by every device the adapter accepts; one that cannot meet a core limit is refused, never reported with a lower one.
- Web tier on phones: `texture_compression_etc2` and `astc` are the compressed formats there (BC is desktop's), so they join slice N11 when a consumer ships compressed textures. `float32_filterable`, `texture_formats_tier1` and `timestamp_query` are often missing; consumers already list them as optional.
- Native tier on the 1.1 path: `binding_arrays` and `multi_draw_indirect_count` need Vulkan 1.2 features and are reported only where the device has them; `immediates` and `multi_draw_indirect` are Vulkan 1.0.
- `timestamp_query_inside_passes` is not reported on Android: a tile-based GPU runs a pass's draws per tile, so a timestamp between two draws measures nothing. `GpuTimer.scope` falls back to pass intervals there.
- `-Dport-validation` and the kept checks are the same on every target.

## Window, input and lifecycle

Two consumer shapes, one core.

- Embedded: a managed host (A2 under .NET) owns the `Activity` and hands over an `ANativeWindow*`; input comes from the host's own views.
- Standalone: a Zig app with no host, the counterpart of `win32.HostWindow` and `linux.HostWindow` (wgz's demo and tests, prism's shell).

Decisions:

- `android.NativeActivity` for the standalone shape, not GameActivity. It is in the framework, so the APK holds no dex (`android:hasCode="false"`) and needs neither Gradle nor a Java compiler. GameActivity is a Java class plus C++ sources to compile into the app; wgz links no C++.
- Text input is the exception. Android reaches an IME only through a Java `InputConnection` on a `View`, and NativeActivity has none: it delivers key events and nothing an IME composes. Slice W5 adds one small Java class (a `View` with an `InputConnection` that forwards commit, composing text and selection over JNI), compiled with `javac` and `d8` by the packaging step. Only an app that turns text input on carries it.
- wgz exports `ANativeActivity_onCreate` through `android.exportActivity(App)`, as `web.exportApp` does for the browser. The activity's main thread is the window thread: it turns callbacks into `input.InputEvent`s on the thread-safe queue and never runs app code. The app's `main` runs on a thread wgz starts, with the same `HostWindow` surface of calls (`wait`, `wake`, `nextEvent`, `setTextInput`) as on Win32 and X11.
- Lifecycle and surface loss live in one pure state machine, `android/lifecycle.zig`, which both shapes drive: window created, resized, destroyed; paused, resumed; focus; low memory. `onNativeWindowDestroyed` must not return while anything renders to the window, so the machine stops the `FrameLoop` and drops the surface inside the callback, keeps the device and everything on it, and rebuilds the surface on the next window. That is what A2's `host_android.zig` and `SurfaceSlot` do today; A2 moves onto it when it lands. A destroyed window is a 0x0 `metrics` event, as an iconified X11 window is.
- Rotation: the port sets `preTransform` to the surface's current transform, which leaves the images in the panel's orientation while wgz exposes no rotation, so a rotated device shows a rotated frame. The swapchain takes `IDENTITY` when the surface supports it (the compositor rotates), and a `Surface.preRotation` for apps that rotate in their own projection is left until a measurement asks for it.

Input mapping:

- Pointer: each `AMotionEvent` pointer id is a wgz pointer id; tool type gives `kind` (finger, stylus, mouse); batched history samples become `move`s in order; `AXIS_VSCROLL` and `HSCROLL` are wheel notches; pressure passes through. `input.max_contacts` already bounds the tables.
- Keys: `AKeyEvent`'s scan code is the Linux evdev code, so `Key` comes from the table X11 uses (keycode − 8). `char` comes from `KeyCharacterMap.get(keyCode, metaState)` over JNI, which calls a framework class and needs no Java of wgz's. Back is a `key` event (`.browser_back`); the app decides whether to finish.
- Metrics: size from the window, `scale` from the configuration's density / 160, `refresh_ns` from the display's refresh rate. `Metrics` gains `safe` (an `input.Rect`, the content rect inside cutouts and system bars; the whole surface on other platforms).
- `close_request` when the system finishes the activity; `focus` from `onWindowFocusChanged`.

## Build and packaging

- `wgz_build.androidApk(b, "wgz", args, .{ .name, .package, .libs, .manifest?, .sdk, .jdk })` makes a signed debug APK from per-ABI `lib<name>.so` files (`Step.Compile`s; the lowest API level among them is `minSdkVersion`) with the SDK's build-tools and no Gradle, through `src/build/android_apk.zig`: `aapt2 link --debug-mode` (the generated manifest, `manifestXml`, or the given one, against the newest platform's `android.jar`), the libraries added as stored zip entries `lib/<abi>/lib<name>.so`, `zipalign -P 16 4`, `apksigner` (run as `java -jar lib/apksigner.jar`) with `~/.android/debug.keystore`, made by `keytool` with the SDK's usual alias and passwords when missing so every debug build on a machine signs alike. The generated manifest: no code, one exported `NativeActivity` with `android.app.lib_name`, MAIN and LAUNCHER, `configChanges` for rotation, size, keyboard, density and UI mode, Vulkan 1.1 required. `text_input` (`javac` and `d8` add the one class) comes with W5, which writes the class.
- `-Dandroid-sdk=<root>` and `-Dandroid-jdk=<dir>` beside `-Dandroid-ndk`, each defaulting to the owner's copy below; the step fails naming the missing piece (build-tools, a platform, a JDK for `apksigner`). On the owner's machine (checked 2026-12-06) the pieces are split across two roots: the Visual Studio SDK `C:\Program Files (x86)\Android\android-sdk` has build-tools 37.0.0 (`aapt2`, `zipalign`, `apksigner`, `d8`) and platforms `android-36` and `android-37.0`; `C:\tools\android-sdk` has the emulator, platform-tools and the API 35 system image, because `sdkmanager` cannot install into the Visual Studio root; the JDK is `C:\Program Files\Android\openjdk\jdk-21.0.8`, the NDK `C:\tools\android-ndk-r27c`. So `-Dandroid-sdk` names the build-tools and platform root, and `adb` and the emulator are found under `-Dandroid-platform-tools` or `PATH`. Dependents that do not package fetch and need none of it.
- Libraries link with a 16 KB max page size (Android 15 devices), as A2's do: `androidApk` sets it on the libraries it packages.
- `zig build android-demo` builds `src/demo_android.zig` (x86_64 and arm64) into `zig-out/android/wgz_demo.apk`; `zig build test-android-apk` installs it, starts it and waits for its line `native side up on <impl>, instance ok` under the tag `wgz_demo` (it also logs `window created` after taking and dropping a reference on its window). Measured on the `a2-api35` emulator on wgpu-native and on the port.
- Writing the APK in Zig (binary XML, zip, signature scheme v2) would drop the build-tools and is not done: the emulator and `adb` come from the same SDK anyway.

## Tests

- Pure, on the host, in `zig build test`: the lifecycle machine under every callback order (destroy while rendering, resume without a window, a second window before the first is gone), the motion and key translation over recorded event bytes, the manifest the APK step writes.
- `zig build test-android` (T1): the headless test exe for x86_64 and arm64 (`-Dandroid-abi` builds one), the first of the device's ABIs there is an exe for pushed to `/data/local/tmp/wgz-test` and run with `adb shell` by `tools/android_test.zig`, which prints the lines that are not a passing test and the device, ABI, API level and counts, and fails when a test does. No APK is needed: the exe opens `libvulkan.so` and uses no window. It is not part of `zig build test`; like `test-windows` it needs its machine. `adb` is in `-Dandroid-platform-tools`, else the pinned `C:\tools\android-sdk\platform-tools`, else on `PATH` (WSL's own `adb` cannot see the Windows emulator); the device is `ANDROID_SERIAL` or the only one attached. It fails naming `adb`, or the device and its state, when there is none to use.
- Every symbol a library imports must be defined by one of its `DT_NEEDED` libraries, or Android refuses to load it, which the link does not catch: `zig build test` builds `tests/android_lib` (wgz's Android helpers on the port, arm64) and `tools/elf_imports.zig` checks it against the NDK's stubs.
- `zig build test-android-window` (W-slices): installs the demo APK, starts it with `am start`, and drives it through the real input path with `adb shell input` (tap, swipe, text, key events), as XTEST does on X11. The demo checks what it received and writes a result file that the step reads with `run-as`. Lifecycle: `input keyevent HOME` and `am start` again for surface loss and return, `wm size` and `user_rotation` for resize and rotation, `screencap` for the rotation check.
- The emulator is the gate (`a2-api35`, plus a 1.1 image for G6); the owner's phone is run by hand before a slice that touches drivers is called done.

## Slices

1. **T1, `test-android`.** The step above and its `adb` plumbing; records the emulator's and phone's Vulkan versions. Depends on nothing.
2. **W1, packaging.** `-Dandroid-sdk`, `androidApk`, a demo APK whose native side only logs. Test: the APK installs and its log line appears; the manifest test. Depends on nothing.
3. **W2, activity, window and lifecycle.** `exportActivity`, `lifecycle.zig`, `android.HostWindow`, the surface over the window on the frame loop, `metrics` with `safe`, identity pre-transform. Tests: the pure machine; on the emulator the demo renders, survives HOME and return with its device and a counter intact, a resize and a rotation (screencap upright). Depends on W1, T1.
4. **W3, pointer input.** Tests: translation over recorded events; `input tap`, `swipe` and a two-finger gesture arrive as the expected downs, moves and ups. Depends on W2.
5. **W4, keys and focus.** The evdev table shared with X11, `char` through `KeyCharacterMap`, Back. Tests: the table; `input keyevent` and a hardware-keyboard text sequence. Depends on W2.
6. **W5, text and IME.** The Java view and `InputConnection`, `setTextInput(enabled, rect)` showing and hiding the soft keyboard, `text` and `preedit` events with the rules of Win32 and X11 (a commit is preceded by an empty preedit). Tests: `input text`; composing text through a test IME installed on the emulator. Depends on W4.
7. **W6, embedded shape.** `android.ChildSurface` over a host's `ANativeWindow*` on the same lifecycle machine; A2 replaces `host_android.zig`'s surface handling and `SurfaceSlot` with it. Depends on W2.
8. **G1 to G6**, above. G1 depends on T1; G2, G3, G4 and G5 on G1; G6 on all of them.
