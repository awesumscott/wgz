# macOS window and input

The macOS counterpart of `surface_win32.zig` and `linux/window.zig`: a window wgz owns, a `CAMetalLayer` surface for both GPU implementations, and pointer, key, text, IME, focus and metrics into `input.InputQueue` under the README's contract ("Keyboard and text input"). Design for task 01M8ZE82Q; nothing is built. Raised by prism's desktop host (prism `docs/desktop-host.md`, "What wgz lacked").

## Facts (2026-12-05)

No Mac is available to this repo; nothing below ran on one.

Measured here, Zig 0.17.1:

- `std.Target` gives macOS a supported range of 15.0 to 27.0. wgz's floor is therefore macOS 15.
- Zig ships `lib/libc/darwin/libSystem.tbd` (SDK settings version 27.0) and the darwin libc headers, including `objc/runtime.h` and `objc/message.h`. It ships no framework stubs and no `libobjc.tbd`.
- `libSystem.tbd` exports `dlopen`, `dlsym`, `pthread_main_np` and `_NSConcreteGlobalBlock`. `objc_msgSend` is not in it: it lives in `libobjc.A.dylib`.
- A cross-compiled executable that links only libSystem therefore links off-Mac. Linking with `-framework X` fails without the SDK ("unable to find framework"). Compiling still needs nothing: the session-rag finding "build-obj needs no SDK" (demo-cd, 2026-08-11).

Read from documentation and source:

- AppKit is main-thread only. GLFW ("must only be called from the main thread"), SDL3 and winit (whose event loop panics off the main thread on macOS) all enforce it. AppKit raises "NSWindow should only be instantiated on the main thread!" otherwise ([GLFW forum](https://discourse.glfw.org/t/glfwcreatewindow-crashes-in-separate-thread-which-also-called-glfwinit/1135), [VLC !7233](https://code.videolan.org/videolan/vlc/-/merge_requests/7233)).
- `-[NSApplication postEvent:atStart:]`: "This method can also be called in subthreads. Events posted in subthreads bubble up in the main thread event queue." (Apple documentation).
- `-[CAMetalLayer nextDrawable]`: "If all drawables are in use, the layer waits up to one second for one to become available, after which it returns nil." `allowsNextDrawableTimeout` defaults to true, and false waits indefinitely.
  - wgpu-hal's Metal surface sets that property to false. Its `acquire_texture` returns `Occluded` for a window that is not visible, "to avoid a 1-second hang in nextDrawable()". It finds the window through the layer's delegate, the backing `NSView`, and calls `NSScreen` and `NSWindow` "main-thread-only" ([wgpu-hal `metal/surface.rs`](https://github.com/gfx-rs/wgpu/blob/trunk/wgpu-hal/src/metal/surface.rs)).
- MoltenVK, given a view, reads `view.layer` through `mvkDispatchToMainAndWait`. Given a `CAMetalLayer`, it does nothing on the main thread. It sets `drawableSize` on the calling thread at swapchain creation, and its natural extent is the layer's bounds times `contentsScale` ([MoltenVK `MVKSurface.mm`, `MVKSwapchain.mm`](https://github.com/KhronosGroup/MoltenVK)).
- KosmicKrisp (Mesa, LunarG) is Vulkan 1.4 conformant on Apple silicon with macOS 26 or later, and is now the recommended driver there. MoltenVK remains the driver for Intel Macs and macOS before 26. MoltenVK apps keep enabling `VK_KHR_portability_enumeration` with `ENUMERATE_PORTABILITY_BIT`, and `VK_KHR_portability_subset` is being removed from the headers ([Khronos, 2026-11-25](https://khronos.org/blog/from-portability-to-conformance-a-new-chapter-for-layered-vulkan-on-apple), [Mesa docs](https://docs.mesa3d.org/drivers/kosmickrisp.html)). Neither source says whether KosmicKrisp needs portability enumeration or offers `VK_EXT_metal_surface`.
- GLFW and SDL3 Cocoa backends ([GLFW `cocoa_*.m`](https://github.com/glfw/glfw/tree/master/src), [SDL3 `src/video/cocoa`](https://github.com/libsdl-org/SDL/tree/main/src/video/cocoa)):
  - Both pump with `nextEventMatchingMask:untilDate:inMode:dequeue:YES` plus `sendEvent:`. GLFW notes that `dequeue:NO` "causes this method never to return".
  - Both wake the loop by posting an `NSEventTypeApplicationDefined` event.
  - Both call `setActivationPolicy:Regular` for an unbundled process, and both call `finishLaunching` (or `run`) once.
  - AppKit sends no `keyUp:` while Command is held. GLFW re-sends those through a local `keyUp` monitor block, and SDL through an `NSApplication` subclass's `sendEvent:`.
  - Modifier keys arrive only as `flagsChanged:`.
  - The Metal view is layer-backed, with `makeBackingLayer` returning a `CAMetalLayer` (SDL). Its `contentsScale` is set from `backingScaleFactor` on backing changes.
  - On ISO keyboards SDL swaps keycodes 10 and 50 (`KBGetLayoutType(LMGetKbdType()) == kKeyboardISO`).
- Chromium's `dom_code_data.inc` has a Mac column: `NSEvent.keyCode` to DOM `code`, as for evdev and Windows ([source](https://github.com/chromium/chromium/blob/main/ui/events/keycodes/dom/dom_code_data.inc)). For a continuous (precise) device, Chromium's wheel ticks are point deltas / `kScrollbarPixelsPerCocoaTick`, which is 40 ([`web_input_event_builders_mac.mm`](https://github.com/chromium/chromium/blob/main/components/input/web_input_event_builders_mac.mm), [review 2226933004](https://codereview.chromium.org/2226933004)).
- `NSScreen.minimumRefreshInterval` (macOS 12): "the shortest refresh interval that the screen supports … the highest refresh rate of the display". `CVDisplayLink` is deprecated as of macOS 15. `NSView.displayLink(target:selector:)` exists from macOS 14.
- `-[NSEvent charactersByApplyingModifiers:]` (macOS 10.15) translates a key event under other modifiers. AppKit gives function keys characters in U+F700–U+F8FF (`NSUpArrowFunctionKey` and the rest).
- `firstRectForCharacterRange:actualRange:` returns screen coordinates. A zero-length range is the insertion point.
- Since macOS 11, system libraries live in the dyld shared cache with no file on disk, and `dlopen` of their path is the supported presence check (macOS Big Sur release notes).

## Decisions

### Objective-C from Zig, no `.m` file

- wgz `dlopen`s `/usr/lib/libobjc.A.dylib` and `/System/Library/Frameworks/AppKit.framework/AppKit`, which brings in Foundation and QuartzCore. It `dlsym`s the runtime: `objc_msgSend`, `objc_getClass`, `sel_registerName`, `objc_allocateClassPair`, `class_addMethod`, `class_addIvar`, `class_addProtocol`, `objc_getProtocol`, `objc_registerClassPair`, `objc_autoreleasePoolPush`/`Pop`. String constants (`NSDefaultRunLoopMode`, notification names) are `dlsym`ed too.
  - The window code links nothing but libSystem, as the X11 code links no libxcb. The port build of a macOS executable then links off-Mac, and `zig build test` links one per architecture (Testing).
  - A `.m` file would need Foundation and AppKit headers to compile, which means the SDK. Linking `-framework AppKit` would need it as well. The SDK's licence ties it to Apple hardware, so wgz neither fetches nor ships it.
- `objc.zig`:
  - `msgSend(Ret, target, sel, args)` casts `objc_msgSend` to the exact C function type. On aarch64 one entry serves every signature. On x86_64 a struct return over 16 bytes (`NSRect`) uses `objc_msgSend_stret`, chosen at comptime from the return type.
  - Classes are made at runtime: `WgzView` (an `NSView`, conforming to `NSTextInputClient`), `WgzWindowDelegate` and `WgzAppTarget`. Their method type encodings are generated at comptime from the Zig function types, and the Zig object is an ivar.
  - The one block wgz needs, the `keyUp` monitor, captures nothing. It is a global block literal laid out in Zig (`isa = &_NSConcreteGlobalBlock`).
  - Prior art: mitchellh's `zig-objc` (used by Ghostty) calls the runtime the same way. It is not taken as a dependency, because wgz carries no Zig dependency beyond `translate_c` (as for X11), and the subset is small.
- Objective-C exceptions are not caught. Every one AppKit could raise at wgz is a misuse, and the misuses are prevented by checks: the thread rule below and nil checks.
- `pump`, `wait` and each AppKit call from another thread (`wake`, `setTextInput`) run inside an autorelease pool, pushed and popped. The render thread makes no Objective-C calls of its own. wgpu-hal wraps `nextDrawable` in its own pool.

### Threads: AppKit on the main thread

- `HostWindow` and `ChildWindow` creation, destruction, `setBounds`, `resizeClient`, `setTitle`, `attach`, `pump`, `wait`, `close` and `createSurface` must run on the process's main thread.
  - Each checks `pthread_main_np()` and returns `error.NotMainThread` (the void ones panic), rather than letting AppKit raise.
  - `metrics`, `setTextInput` and `wake` are callable from any thread, as on Win32 and X11.
- The README's rule "create and pump the window on one thread; render on the loop's thread" holds unchanged. On macOS, the window's thread is the main thread.
  - `FrameLoop.start` puts the loop on a spawned thread. Frames then continue while the main thread is inside an AppKit tracking loop (live resize, menus), because that loop runs inside `sendEvent:` in `pump`.
  - `FrameLoop.run` on another thread works the same way.
- The surface is presented from the render thread. Metal and `CAMetalLayer`'s `nextDrawable`/`present` are thread-safe, and neither implementation needs the main thread when it is given the layer (Facts).
  - The layer's `contentsScale` and its view's geometry are set only on the main thread, by wgz. `drawableSize` is set by the implementation at configure, on the render thread.
  - `FrameLoop.stop`, joined from the main thread, cannot deadlock against the render thread, because neither implementation dispatches to the main thread with a layer.

### One-thread frame loop

- A consumer whose callbacks must run on the thread that called `FrameLoop.run` (raised by prism's desktop host, its one-thread contract) has, on macOS, a problem: that thread is the main thread, which must also pump the window. The two cannot be separate threads there.
- So `frame_loop` gains `Options.host: ?LoopHost`, `struct { ctx, pump: fn (ctx) void, wait_ns: fn (ctx, u64) void, wake: fn (ctx) void }`.
  - With it set, every sleep of the loop pumps the window first. It then returns at once if the mailbox's waker holds a wake, else it blocks in `wait_ns` for the same bound the waker sleep would have had.
  - The waker's `wake` also calls `host.wake`, so a post, resize or input push from any thread ends that wait.
  - `HostWindow.loopHost()` returns the `LoopHost` for a window. The window is created on that thread before `run`, and its close requests reach the tick through the input queue as before.
- It is platform-neutral: `win32.HostWindow` and `linux.HostWindow` provide `loopHost()` too. So it is tested on Linux and Windows in `frame_loop_window_tests.zig`, as a third mode beside `spawned` and `caller`.
- Cost, inherent to one thread: while AppKit runs a tracking loop on the main thread (live resize, an open menu) the frame loop is inside `pump`, so no frame is drawn until it returns. The layer shows its last frame, scaled. Win32's modal move/size loop does the same.

### Surface: the `CAMetalLayer`, given as the layer

- `WgzView` is layer-backed (`wantsLayer`, with `makeBackingLayer` returning a `CAMetalLayer`, `wantsUpdateLayer` true), as SDL's Metal view is. The layer's delegate is the view, which wgpu-hal follows to the window for its occlusion check.
- `surface.Surface.fromMetalLayer(instance, layer)`, beside `fromHwnd` and `fromXcbWindow`:
  - wgpu-native takes `WGPUSurfaceSourceMetalLayer`.
  - The port reads the same chain and calls `vkCreateMetalSurfaceEXT` with `VkMetalSurfaceCreateInfoEXT.pLayer`. The view itself is never passed, so neither implementation hops to the main thread (Facts).
- Port:
  - `vk.zig` loads `libvulkan.1.dylib` (the Vulkan SDK's loader, found on the default `dlopen` path), then `@executable_path/../Frameworks/libvulkan.1.dylib` (an app bundle).
  - The instance enables `VK_EXT_metal_surface`. When the loader offers `VK_KHR_portability_enumeration`, the instance enables it and sets `VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR`, so MoltenVK is enumerated.
  - The device enables `VK_KHR_portability_subset` when the device offers it (the spec requires that). It is named as a string, since the extension is leaving the headers.
  - `vk.zig` hand-declares the create-info struct, as it does Win32's, and `fake_vk.zig` models the surface with its extent following the layer.
  - Whether the port's device rules (Vulkan 1.3 and the features in `vulkan-backend.md`, "Adapter reporting") accept MoltenVK and KosmicKrisp is measured in M2. A driver they refuse leaves wgpu-native as that Mac's implementation.
- wgpu-native on macOS: the `wgpu-macos-aarch64-release` and `wgpu-macos-x86_64-release` zips, lazy like the others, linked with the frameworks its static library needs (Metal, QuartzCore, Foundation and any others the link names; M2 records the list). The link needs the SDK, so a wgpu-native macOS build happens on a Mac, where Zig finds the SDK through `xcrun`.
- `createSurface` is a main-thread call, as on X11, because the view and its layer are made there. The surface is released before the window is destroyed, as on Win32.
- Hidden or occluded windows get no acquires. Without that, `nextDrawable` could wait a second, or forever with wgpu-hal's setting, and `FrameLoop.stop` would wait with it. So under Metrics, an invisible window reports 0 x 0, and the loop ticks without acquiring.

### Event loop, wait, wake

- First `HostWindow.create` in a process that has not finished launching:
  - `[NSApplication sharedApplication]`, `setActivationPolicy:Regular`, a main menu holding only the application menu with Quit (⌘Q), `finishLaunching`. Each `HostWindow` made visible calls `[NSApp activate]` (macOS 14+).
  - When the process has already launched (a host app running its own `NSApplication`), wgz touches none of the application state.
- `pump`: wgz's application-defined events are dropped, and `nextEventMatchingMask:… untilDate:distantPast … dequeue:YES` plus `sendEvent:` runs until no event is left. It returns false once the window is closed.
- `wait(timeout_ms)`:
  - It returns at once when a `wake` is pending (an atomic flag, cleared).
  - Otherwise it blocks in `nextEventMatchingMask:… untilDate:<now + timeout>` (`distantFuture` for `maxInt(u32)`) with `dequeue:YES`, and dispatches the event that ended it, since `dequeue:NO` does not return (GLFW). A hook can therefore run inside `wait` as well as inside `pump`.
- `wake()`: sets the flag. When the flag was clear, it posts one application-defined event with `postEvent:atStart:YES`, documented safe from any thread. Wakes before a wait count as one, as on Win32.
- A `ChildWindow` of a foreign `NSView` has no pump. The host's run loop delivers its events, because AppKit dispatches to views through the responder chain.

### Metrics, scale, refresh, hidden

- `Metrics.width`/`height` are physical pixels: the view's bounds through `convertSizeToBacking:`.
  - `scale` is the window's `backingScaleFactor`, 1.0 or 2.0. macOS renders its "scaled" modes at 2 and resamples, so it is never fractional.
  - `WgzView` is flipped, so local coordinates have y down, and points times the scale are pixels.
  - `setFrameSize:` and `viewDidChangeBackingProperties` publish a `metrics` event and call the hook (main thread). The second also sets the layer's `contentsScale`.
- `setBounds` and `resizeClient` take physical pixels and divide by the scale; an odd pixel count is a half point. A child of a foreign view whose parent is not flipped has its y mirrored against the parent's height.
- `refresh_ns`:
  - `minimumRefreshInterval` of the window's `screen`, in nanoseconds, rounded: the highest rate, so 120 Hz on a ProMotion display. 0 when the window has no screen.
  - Re-read on `NSWindowDidChangeScreenNotification` and `NSApplicationDidChangeScreenParametersNotification`.
  - Neither `CVDisplayLink` (deprecated in 15) nor `CADisplayLink` is used. `frame_loop` paces by the present and by `Tick.poll_ns`, as on the other platforms, and needs only the interval.
- `lines_per_notch` and `chars_per_notch` stay 3. macOS's scroll-speed setting is an acceleration curve, already applied to the deltas, not a line count.
- Hidden: a window is hidden when it is miniaturised (`windowDidMiniaturize:`) or its `occlusionState` lacks `Visible` (`windowDidChangeOcclusionState:`).
  - Hidden is a `metrics` event of 0 x 0 at the current scale, as Win32's minimise and X11's unmap are. Visible again publishes the last size, and a resize while hidden is kept.
  - A child of a foreign view follows its window's notifications, subscribed in `viewDidMoveToWindow`.
- No damage hook: the window server keeps every window's contents, so nothing is ever owed for an expose.

### Close, title, activation

- `windowShouldClose:` returns NO, sets the close request and pushes `InputEvent.close_request` onto the attached child's queue. `takeCloseRequest` and `close` work as on Win32 and X11: `close` is `[window close]` with `releasedWhenClosed` off, the object lives until `destroy`, and `pump` returns false from then on.
- ⌘Q, when wgz made the menu, is a close request on every open `HostWindow` (its target is `WgzAppTarget`, not `terminate:`), so the consumer decides as for the close button.
- `setTitle` takes UTF-8, as on X11.

### Pointer

- Mouse:
  - Id `input.legacy_mouse_id`. Buttons from `mouseDown:`, `rightMouseDown:` and `otherMouseDown:` (`buttonNumber` 2, 3 and 4 are `middle`, `x1` and `x2`), with `down` on the first button and `up` on the last, as elsewhere.
  - Control-click stays `primary`, with no `ctrl` in pointer events: it is a `mouseDown:` with the Control flag, as a browser on macOS reports it.
  - `acceptsFirstMouse:` is YES, so the click that activates the window is delivered, as on Win32.
- Enter, leave and hover come from an `NSTrackingArea` (entered/exited, moved, active always, in visible rect, enabled during drag). A drag that leaves the view keeps `mouseDragged:` until the `up` (AppKit's implicit capture). A `leave` during a drag is held until the `up`, as on X11.
- Wheel, from `scrollWheel:`. Momentum events are wheels too, as in browsers.
  - `hasPreciseScrollingDeltas` (trackpad, Magic Mouse): `.smooth`, `scrollingDeltaY / 40` notches, Chromium's points per Cocoa tick.
  - Otherwise: `.notch`, `deltaY` lines as notches. They are fractional under acceleration.
  - Sign: `deltaY` positive is away from the user, Win32's sign, and the user's natural-scrolling setting is honoured as delivered, as browsers do. `wheel_x` is `−deltaX` (positive right). The x sign is confirmed hands-on.
- Pen: a mouse event with subtype `NSEventSubtypeTabletPoint` is kind `pen`, with `pressure` from the event and id `0x4000_0000 | deviceID` from `tabletProximity:`.
- No touch and no gestures: a Mac has no touchscreen, and trackpad gestures (magnify, rotate, swipe) have no `InputEvent`.

### Keys and focus

- `Key` from `NSEvent.keyCode` alone, through `input.keyFromMac` and its inverse `macFromKey` (pure, tested on every host), from Chromium's Mac column. So native and web agree on one machine, as on Linux.
  - Exception: on an ISO keyboard (`KBGetLayoutType(LMGetKbdType())`, HIToolbox, `dlsym`ed) codes 10 and 50 are swapped first, as SDL does, because `Key` is the physical position and macOS reports those two keys crossed there. Whether Chromium agrees on ISO is recorded hands-on.
- Modifiers arrive as `flagsChanged:` only, so they are derived:
  - The key went down when its side's device-dependent bit (the `NX_DEVICE*` masks in the low bits of `modifierFlags`) is now set, and up when clear.
  - With those bits absent, as in a synthesised event, the device-independent bit and `HeldKeys` decide, as GLFW does.
  - Caps Lock sends one `flagsChanged:` per toggle. wgz delivers a `down` and an `up` for it at once, with `mods.caps` the new lock state on both, so no key is ever held for the length of a lock.
- `mods` is the event's `modifierFlags`, already the state after the event: Shift → `shift`, Control → `ctrl`, Option → `alt`, Command → `super`, Caps Lock → `caps`. Option is macOS's AltGr too, so a character typed with Option is `text` and `char` with `alt` set.
- `repeat` is `isARepeat`.
- ⌘ key releases: a local `keyUp` monitor (installed once with the first keyboard child) passes a Command `keyUp` to the wgz view that is its window's first responder, as GLFW does, and returns every event unchanged.
- `performKeyEquivalent:` returns NO, so menus keep their equivalents; an unclaimed ⌘ key then reaches `keyDown:` as a key event.
- `KeyEvent.char`:
  - The event's `characters`. With Control or Command held, `charactersByApplyingModifiers:` with those two cleared, so ⌘C is `c` and ⌃⇧C is `C`.
  - 0 when the result is empty (a dead key), more than one scalar, a control character or U+F700–U+F8FF (AppKit's function keys, which `isTextCodepoint` would otherwise pass). `flagsChanged:` keys have 0.
- Focus:
  - `focus` true when the view is first responder of the key window, false when either goes (`resignFirstResponder`, `windowDidResignKey:`, which also covers ⌘-Tab).
  - Loss delivers, in this order: the clearing preedit, an `up` for every held key, then `focus` false (README).
  - `acceptsFirstResponder` is `ChildOptions.keyboard`. A keyboard child takes first responder on pointer down, and `HostWindow.attach` makes it first responder (Win32 forwards `WM_SETFOCUS`).
  - With `keyboard` off nothing is produced and `setTextInput` does nothing.

### Text and IME

- `WgzView` conforms to `NSTextInputClient`. Its `inputContext` is nil while text input is off, so the input method is detached, as Win32 detaches the IME.
- While text input is on, `keyDown:` queues the `key` event, then gives the event to `[[self inputContext] handleEvent:]` unless Command is held. Text input (input methods, dead keys, the press-and-hold accent menu) is then the system's. Results arrive synchronously inside that call, after their key event:
  - `insertText:replacementRange:` (`NSString` or `NSAttributedString`) is `text`: one event per codepoint (UTF-16 pairs joined), control characters dropped. With a composition showing, an empty `preedit` comes first.
  - `setMarkedText:selectedRange:replacementRange:` is the composition, including a pending dead key, which macOS shows as marked text. With `ChildOptions.preedit` it is `InputEvent.preedit`: whole, UTF-8, clipped to 256 bytes, with `cursor` as the selected range converted from UTF-16 units to byte offsets. Without the option, see Owner questions.
  - `unmarkText` gives an empty `preedit`.
  - `doCommandBySelector:` does nothing: the key event already went out.
  - `firstRectForCharacterRange:actualRange:` returns the caret rectangle given to `setTextInput` (physical pixels, so divided by the scale, then view to window to screen). The candidate window sits there.
  - `hasMarkedText`, `markedRange` and `selectedRange` follow the composition. `validAttributesForMarkedText` is empty, `attributedSubstringForProposedRange:` nil and `characterIndexForPoint:` `NSNotFound`.
- `setTextInput(enabled, caret)` from any thread:
  - It stores the flag atomically and the caret under a spin lock, so gating is immediate. When the state or caret changed, it posts an application-defined event.
  - The main thread then calls `invalidateCharacterCoordinates` (caret moved), or `discardMarkedText` plus the clearing `preedit` (turned off mid-composition).
- Not used: `UCKeyTranslate` and TIS keyboard layouts. AppKit already translated the event, and the input context does the rest.

### API

`wgz.macos` (macOS only), mirroring `wgz.win32` and `wgz.linux` name for name.

```zig
pub const Error = error{ NotMainThread, NoDisplay, CreateWindowFailed }; // NoDisplay: AppKit did not load, or no window-server session
pub const MetricsHook = *const fn (ctx: ?*anyopaque, m: input.Metrics) void;
pub const ChildOptions = struct { x: i32 = 0, y: i32 = 0, width: u32 = 1, height: u32 = 1, keyboard: bool = false, preedit: bool = false };
pub const Parent = union(enum) { host: *HostWindow, nsview: *anyopaque };

pub const ChildWindow = struct {
    input: input.InputQueue,
    pub fn create(alloc, parent: Parent, opts: ChildOptions) !*ChildWindow; // main thread
    pub fn destroy(self) void;
    pub fn setMetricsHook(self, hook: ?MetricsHook, ctx: ?*anyopaque) void;
    pub fn setBounds(self, x: i32, y: i32, w: u32, h: u32) void; // physical pixels
    pub fn setTextInput(self, enabled: bool, caret: input.Rect) void; // any thread
    pub fn metrics(self) input.Metrics; // any thread
    pub fn createSurface(self, instance: gpu.Instance) gpu.Error!surface.Surface; // main thread
};

pub const HostWindow = struct {
    pub fn create(alloc, title: []const u8, width: u32, height: u32, visible: bool) !*HostWindow; // main thread
    pub fn destroy(self) void;
    pub fn attach(self, child: *ChildWindow) void;
    pub fn resizeClient(self, width: u32, height: u32) void;
    pub fn setTitle(self, title: []const u8) void;
    pub fn pump(self) bool;
    pub fn takeCloseRequest(self) bool;
    pub fn close(self) void;
    pub fn wait(self, timeout_ms: u32) void;
    pub fn wake(self) void; // any thread
    pub fn loopHost(self) frame_loop.LoopHost; // M6, also on win32 and linux
};
```

Differences from Win32 and X11, each forced:

- The main-thread rule, enforced with `NotMainThread`.
- No damage hook, `fd`, `imeFd` or `pump` on `ChildWindow`: the window server keeps contents, and a foreign parent's run loop delivers the events.
- No `mouse_in_pointer` and no DPI-awareness call.
- `Parent.nsview` is the embedding case: an `NSView*` of a host that runs its own `NSApplication`.

Source:

- `src/macos/`:
  - `objc.zig`: the runtime, `msgSend`, class building, type encodings, the global block.
  - `appkit.zig`: the constants, structs and selectors used.
  - `window.zig`: the API above.
  - `view.zig`: `WgzView`'s methods.
  - `keys.zig`: the pure modifier, `char` and wheel rules.
  - `text.zig`: the pure UTF-16, range and caret conversions.
  - Tests sit beside each file.
- `input.keyFromMac`/`macFromKey` in `input.zig`, and `demo_macos.zig` at the top level.

### Testing

No Mac runs here, and there is no CI. The work splits three ways.

- **Off-Mac, in `zig build test` (gate):**
  - Pure tables and rules:
    - `keyFromMac`/`macFromKey`: the table round-trips and agrees with a checked-in copy of Chromium's Mac column. The ISO swap is covered too.
    - The `flagsChanged:` derivation over device-dependent bits and without them, and the Caps Lock pair.
    - `modifierFlags` to `Mods`, and the `char` filter (function-key range, controls, multi-scalar).
    - The wheel conversion (precise / 40, lines, signs), points to pixels and the flips, and `minimumRefreshInterval` to `refresh_ns`.
    - Marked text (UTF-16 plus `NSRange`) to `Preedit` with byte ranges and the 256-byte clip, the caret rectangle to screen points, and `insertText:` UTF-16 to codepoints.
  - `objc.zig` at comptime: the type encodings of the method signatures used (`NSRect`, `NSRange`, `id`, `SEL`, `BOOL`) equal the runtime's strings, and the `msgSend` variant chosen per architecture and return type.
  - The port's Metal surface against `fake_vk.zig`: chain read, `VK_EXT_metal_surface`, the portability flag and extension when offered, the extent following the fake layer.
  - `port-link` links the test executable for `aarch64-macos` and `x86_64-macos` with the port (libSystem only). Every declaration of `src/macos/` is referenced from it, so the bodies are analysed (the session-rag finding: lazy analysis skips what nothing references).
  - The one-thread loop (M6) on Linux and Windows.
- **On a Mac, `zig build test` (both implementations where the port's device is accepted):**
  - Windows are real and events are synthesised: `NSEvent`'s `keyEventWithType:…`, `mouseEventWithType:…` and `otherEventWithType:…`, and a `CGEventCreateScrollWheelEvent` turned into an `NSEvent` for precise and line wheels.
  - They are sent to the window or view directly, so no Accessibility permission is needed, and focus tests do not depend on the test runner being the active app (macOS 14's cooperative activation).
  - The input method is a fake: the tests call the `NSTextInputClient` methods in the order the system does, as the Win32 tests feed a fake composition source.
  - The tests need a logged-in GUI session. Without one they fail naming it, never skip (as with Xvfb, Linux ruling 4).
  - Pixels are not read back: capture needs Screen Recording permission. The surface tests check configure, acquire and present statuses and the frame-loop behaviour, and the picture is a hands-on item.
- **Hands-on on a Mac:** the M7 checklist, each item recorded seen or not seen with the Mac model, macOS version and Vulkan driver, as the README's "Not yet tested" list does for Windows.
- An agent without a Mac lands a slice's off-Mac part, then hands its on-Mac list to the owner. The slice is submitted, not done, until that run is recorded in the task.

## Slices

Each needs 01M8ZE82Q. Each is done when the Linux gate passes (`zig build test`, the port leg, both `test-windows` legs, `check-style`, `tools/coverage.sh --check`), `zig build test` passes on a Mac (both implementations where the port's device is accepted), and the slice's hands-on items are recorded. Tests are written first.

1. **M1, runtime, windows, metrics** (01M93Y6BV).
   - `objc.zig`, `appkit.zig`, `HostWindow` and `ChildWindow` (both parents): NSApp setup, menu and activation, the thread check, bounds, title, close request, `pump`/`wait`/`wake`, metrics (size, backing scale, `refresh_ns`, hidden), the metrics hook. `port-link` gains both macOS targets.
   - First step on the Mac: an unbundled Zig-linked executable gets `backingScaleFactor` 2 on a Retina display. If not, the demo and tests are wrapped in a minimal `.app` with `NSHighResolutionCapable`, and that is recorded here.
   - Off-Mac: the encodings, `msgSend` selection, the conversions, and the macOS link.
   - Mac: a hidden host and child report their size; `resizeClient` gives one `metrics` event and one hook call; `windowShouldClose:` is a close request reported once, the window stays, and `close` makes `pump` false; ⌘Q's action is a close request; `wake` from another thread ends a 10 s `wait` early, and a wake before the wait ends it at once; create on another thread is `NotMainThread`; miniaturise gives 0 x 0, and deminiaturise the size again.
   - Hands-on: the window comes to the front with a menu bar named after the process, and a move to a display at another scale or rate changes `scale`/`refresh_ns`.
2. **M2, surface, frame loop, demo** (01M93Y6BX). Needs M1.
   - `Surface.fromMetalLayer`; the wgpu-native macOS packages and framework link; the port's loader names, metal surface and portability rules; the frame-loop window tests on macOS; `zig build demo-macos -- [seconds] [--inject]`.
   - First step on the Mac: record which driver the loader finds (MoltenVK, KosmicKrisp) and whether the port's adapter rules accept it.
   - Accepts: configure, acquire and present succeed on wgpu-native, and on the port where accepted, before and after a resize; the frame-loop tests pass in both modes; an occluded or miniaturised window is not acquired and `FrameLoop.stop` stays under its tested bound; the fake-driver tests pass off-Mac.
   - Hands-on: the demo's colour is right; a live resize keeps drawing; ProMotion paces at 120 Hz; memory stays flat over ten minutes.
3. **M3, pointer** (01M93Y6BY). Needs M1.
   - Accepts: synthesised mouse events give `enter`, `move`, `down`/`up` for the five buttons with `button` and `buttons`, and the first click on an inactive window is delivered; a drag ending outside gives `up` then `leave`; a line wheel of 1 is one `.notch`, and a precise delta of 40 is one `.smooth` notch; a tablet point gives kind `pen` with its pressure.
   - Hands-on: the x sign on a mouse tilt and a trackpad swipe, natural scrolling on and off, momentum, and a Wacom pen if one is at hand.
4. **M4, keys and focus** (01M93Y6BZ). Needs M1.
   - `input.keyFromMac`/`macFromKey`, the ISO swap, `flagsChanged:`, Caps Lock, `mods`, repeat, the ⌘ `keyUp` monitor, `KeyEvent.char`, first responder and focus, `ChildOptions.keyboard`.
   - Accepts: the Win32 and X11 key and focus tests' cases (physical keys, `repeat`, Shift on its own event, Caps Lock, focus loss releasing held keys before `focus == false`, `keyboard` off); ⌘C gives `c` with `super`, and its `up` arrives; Option+2 under US gives `™`; arrows give `char` 0.
   - Hands-on: an ISO keyboard (and what Chromium reports there), a non-US layout, ⌘-Tab releasing held keys, ⌘Q.
5. **M5, text and IME** (01M93Y6C0). Needs M4.
   - `NSTextInputClient`, `setTextInput` from any thread, `insertText:` → `text`, marked text → `preedit` (with the option), the caret rectangle, the clearing rules.
   - Accepts, with the fake input method: a commit arrives as `text` codepoints (a CJK string, a non-BMP codepoint) after its key event; marked text with `preedit` gives the whole composition with its byte cursor, and the commit is preceded by an empty one; `setTextInput(false)` and focus loss mid-composition clear it before the releases; text input off gives no `text`; ⌘ keys type nothing; `firstRectForCharacterRange:` returns the caret in screen points and follows a moved window.
   - Hands-on: Japanese (Kotoeri) and Pinyin with the candidate window at the caret, Option dead keys (´ then e is é), the press-and-hold accent menu, emoji from the Character Viewer.
6. **M6, one-thread frame loop** (01M93Y6C2). Needs M2.
   - `frame_loop.LoopHost`, `Options.host`, `HostWindow.loopHost` on macOS, Win32 and X11.
   - Accepts: the frame-loop window tests' third mode passes on Linux (Xvfb), on Windows and on a Mac; a post or resize from another thread ends the host wait; a close request ends the run without a second thread.
   - Hands-on: what a live resize shows in this mode.
7. **M7, hands-on pass on a Mac** (01M93Y6C3). Needs M2 to M6.
   - The slices' hands-on items in one pass, plus a second display (another scale and rate), a mirrored pair, an app made fullscreen by the green button, and a child in a foreign `NSView`. Each is recorded seen or not seen, with the Mac model, the macOS version and the Vulkan driver.

## Owner questions

1. **Composition without `preedit`.** AppKit hands an `NSTextInputClient` the marked text to draw; I found no mode in which the input method draws an inline composition for a custom view. So without `ChildOptions.preedit` a macOS composition, and a pending dead key, is invisible until committed, and only the candidate window shows. The choice:
   - the option stays opt-in, and the composition stays invisible without it;
   - or a macOS window delivers `preedit` regardless.
   Linux W4 (text-input-v3) has the same choice open, so one ruling can settle both.
2. **Which Macs.** Zig 0.17 sets the floor at macOS 15. Intel Macs run 15 and 26 but not KosmicKrisp. The design compiles and links both architectures off-Mac. The hands-on pass needs at least one Mac; which one(s) (Apple silicon or Intel, macOS version, a Retina or ProMotion display, an ISO keyboard), and is Intel to be supported, i.e. hands-on tested?
3. **The port's suites on a Mac.** M2 makes the port present on a Mac when its device rules accept the driver. Making the port's whole test suite pass on MoltenVK or KosmicKrisp (portability-subset gaps, skips per OS) is not designed. Is it wanted, as its own task under the Vulkan backend?
