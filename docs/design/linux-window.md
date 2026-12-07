# Linux desktop window and input

The Linux counterpart of `surface_win32.zig`: a window wgz owns, its Vulkan surface, and pointer, key, text, focus and metrics into `input.InputQueue` under the contract the Win32 and web backends already meet (README, "Keyboard and text input"). Design for task 01M8R44HM; nothing is built.

## Measured facts (2026-12-03)

This box: WSL2, WSLg 1.0.73 (XWayland on `:0`, a Weston socket `wayland-0`), Mesa lavapipe (llvmpipe, LLVM 19.1.7), Xvfb and X.Org 24.1.6, no real GPU visible to Linux.

- lavapipe offers `VK_KHR_xcb_surface`, `VK_KHR_xlib_surface`, `VK_KHR_wayland_surface` and `VK_EXT_headless_surface`. `libvulkan_lvp.so` and `libvulkan_intel.so` both link `libxcb.so.1` (with its dri3, present, shm, sync, xfixes and randr parts), `libX11-xcb.so.1` and `libwayland-client.so.0`, so those libraries are in the process whenever a Mesa driver is.
- A window made on one X connection takes a Vulkan surface on another. A C probe made a parent and a child window on connection A, gave `vkCreateXcbSurfaceKHR` a second connection B, presented a clear colour and read it back with `GetImage` on A: red, then green after a resize done through A. Identical on Xvfb and on WSLg's XWayland. The window must exist on the server before B names it (one round trip on A).
  - Surface there: 3 images minimum, `B8G8R8A8_SRGB` and `B8G8R8A8_UNORM`, all four present modes, queue family 0 presents.
  - After a resize the old swapchain still acquires and presents with `SUCCESS` (no `OUT_OF_DATE`, no `SUBOPTIMAL`), and `currentExtent` follows the window. So the resize must come from the window thread; the port's `currentExtent` check before an acquire also catches it.
  - Nothing ever read B's events, and none were queued after six presents and a resize.
- Xvfb and XWayland both have XKEYBOARD, XInputExtension, XTEST, RANDR, MIT-SHM and Present, use the `evdev` XKB rules (keycode 38 is `a`, so keycode = evdev code + 8), and set no `Xft.dpi`.
- WSLg's compositor, listed over the raw wire protocol: `wl_compositor` 4, `wl_shm`, `xdg_wm_base` 1, `wl_seat` 7, `wp_viewporter`, text-input **v1** only. No `text-input-v3`, fractional-scale, xdg-decoration, cursor-shape or linux-dmabuf.
- Installed: `libxkbcommon.so.0`, `libdecor-0.so.0`, `xkbcomp`, `setxkbmap`, `xauth`, `dbus-daemon`. Not installed: any Wayland compositor that runs headless, `xdotool`, ibus, fcitx5, the libwayland and xkbcommon headers.
- Read from source, not measured here:
  - ibus's XIM server commits `COMPOUND_TEXT` made by `Xutf8TextListToTextProperty(XCompoundTextStyle)` and offers no other encoding ([ibus `client/x11/main.c`](https://github.com/ibus/ibus/blob/main/client/x11/main.c)), so CJK commits arrive in JIS X 0208, GB 2312 or KS C 5601 segments.
  - fcitx5 serves `org.fcitx.Fcitx.InputContext1` on the session bus (`ProcessKeyEvent` `uuubu` → `b`, `SetCursorRect` `iiii`, signals `CommitString` `s` and `ForwardKey` `uub`) ([fcitx5 `dbusfrontend.cpp`](https://github.com/fcitx/fcitx5/blob/master/src/frontend/dbusfrontend/dbusfrontend.cpp)).

## Decisions

### X11 first, then Wayland

- X11 reaches every Linux desktop (XWayland on the Wayland ones, WSLg included), and all of it gates here against a real server: Xvfb with XTEST for input and `GetImage` for pixels.
- Wayland is second, for what X11 cannot give: an unblurred window under a fractional scale, touch on compositors that do not pass it to XWayland, and a future without XWayland. Its gate needs a compositor wgz writes itself (below).
- `Backend.auto` picks X11 until the Wayland slices land. After that it picks Wayland when `WAYLAND_DISPLAY` is set and the window can be decorated (server-side xdg-decoration, or `libdecor-0.so.0` loads), else X11 when `DISPLAY` is set, else Wayland. `WGZ_BACKEND=x11|wayland` overrides. The decoration clause follows ruling 2.

### Client libraries

The Vulkan WSI fixes the floor. `VK_KHR_xcb_surface` takes an `xcb_connection_t*` and `VK_KHR_wayland_surface` a `wl_display*` and `wl_surface*`; the driver calls libxcb and libwayland on them, and wgpu-native's `WGPUSurfaceSourceXCBWindow` and `WGPUSurfaceSourceWaylandSurface` carry the same pointers. Neither implementation can present without the driver's own client library, and the driver has already loaded it. So "one language to the driver" stops at these handles, as it stops at `libvulkan.so.1`.

- **X11: the wire protocol in Zig, and libxcb only as the driver's handle.** wgz speaks X11 on its own socket (connection A) for windows, input and everything else. For the surface it `dlopen`s `libxcb.so.1` and opens a second connection B, which it passes to Vulkan and otherwise only drains and closes: `xcb_connect`, `xcb_connection_has_error`, `xcb_poll_for_event`, `xcb_disconnect`.
  - Evidence: the probe above. Chromium's GPU process presents the same way, to windows another process created (its architecture, not measured here).
  - The window thread owns A and the driver owns B, so no socket is shared between the window and render threads.
  - Without `libxcb.so.1` the window and its input still work and `createSurface` returns `CreateFailed`.
  - No headers, no link-time dependency, no `zigx` package: the subset is about 25 requests, and wgz carries no Zig dependency beyond `translate_c`.
  - Xlib is not used. `VK_KHR_xlib_surface` adds nothing over xcb.
- **Wayland: libwayland-client as the transport, protocol logic in Zig.** Object ids belong to a connection, so the `wl_surface` Vulkan gets must be a proxy on the display wgz itself uses; a second connection cannot work. wgz `dlopen`s `libwayland-client.so.0` and uses its generic, non-variadic entry points: `wl_display_connect`, `wl_proxy_marshal_array_flags` (1.20, 2021), `wl_proxy_add_dispatcher`, `wl_display_prepare_read`/`read_events`/`dispatch_pending`/`flush`. Interfaces are `wl_interface` tables written in Zig; no wayland-scanner, no headers, no generated C.
- **libdecor for decorations where the compositor draws none** (GNOME; ruling 2). wgz `dlopen`s `libdecor-0.so.0` on the same `wl_display` and lets it create the `xdg_toplevel` (`libdecor_new`, `libdecor_decorate`, `libdecor_frame_map`, `libdecor_frame_set_title`, `libdecor_dispatch`); its callbacks are plain function-pointer tables. With server-side xdg-decoration offered, wgz asks for that and skips libdecor. Without the library and without server-side decoration, `auto` takes X11 and an explicit Wayland window is undecorated.
- **xkbcommon, Xlib's XIM, libwayland-cursor: not used.** The driver needs none of them, so each would be C that wgz chose. Their jobs are done in Zig (keymaps, compose, cursors, below).

### Vulkan surface

- `surface.Surface.fromXcbWindow(instance, connection, window)` and `fromWaylandSurface(instance, display, wl_surface)`, beside `fromHwnd`.
- Port: the instance enables `VK_KHR_xcb_surface` and `VK_KHR_wayland_surface` when offered; `surface.zig` reads the two source chains; `vk.zig` hand-declares the two create-info structs as it does Win32's; `fake_vk.zig` models both.
- A `ChildWindow` owns connection B (X11) or the display (Wayland). The surface must be released before the window is destroyed, as on Win32.
- Order on X11: create and map on A, one round trip, then the surface on B.

### Event loop and threads

`frame_loop` is already platform-neutral and unchanged in shape: create and pump the window on one thread, render on the loop's thread.

- The window thread owns A (or the Wayland default queue), the keymap, the IME connection and every decode. `pump()` reads without blocking, as Win32's does.
- New, because Linux has no `MsgWaitForMultipleObjects` behind a sleep: `HostWindow.wait(timeout_ms)` (Win32: `MsgWaitForMultipleObjectsEx` on an auto-reset event, `wake` sets it; `maxInt(u32)` waits forever on both) blocks in `poll` on the display socket, the IME socket, a repeat timer and an `eventfd`; `HostWindow.wake()` writes the `eventfd`.
- `setTextInput` from any thread stores the state atomically and writes the `eventfd`, the counterpart of the posted `WM_WGZ_TEXT_INPUT`: gating is immediate, the IME part applies when the window thread next pumps.
- The metrics hook runs on the window thread and calls `loop.resize`, as in `demo_win32`.
- Wayland: Mesa's WSI puts its objects on its own event queue on the render thread; the window thread uses `prepare_read`, `poll`, `read_events`, `dispatch_pending` on the default queue, the pattern libwayland documents for two threads.
- One addition to `frame_loop`: `FrameLoop.invalidate()` owes a frame (`Tick.forced`) and wakes. An X server without a compositor (i3, Xvfb) discards window contents, so `Expose` calls it through a `DamageHook` set like the metrics hook. Wayland and composited X never need it.

### Keys

- `Key` comes from the keycode alone: X11 keycode − 8 and Wayland's `wl_keyboard.key` are both the evdev code, mapped by one table `input.keyFromEvdev` (pure, tested on every host). This is how Chromium derives `KeyboardEvent.code` on Linux, so native and web agree on one machine. An X server with other keycodes (measured: none of Xvfb, XWayland) yields wrong keys outside the alphanumeric block; not handled.
- Repeat. X11: XKB detectable auto-repeat (`PerClientFlags`), so a repeat is a press with no release and `repeat` is "already in `HeldKeys`". Wayland: the client repeats, from `repeat_info`, on the `wait` timer.
- `mods` is the state after the event, but both protocols report it before (X `state`) or afterwards (`wl_keyboard.modifiers`). So it is computed: the reported state, plus or minus the bits the key itself carries in the keymap's modifier map (a lock modifier locks at its press and, as the server does, unlocks at the release of a press that found it locked; a release clears a bit only if no other held key carries it). Shift, Control, Mod1 and Mod4 map to `shift`, `ctrl`, `alt` and `super`, Lock to `caps`. AltGr is Mod5 and sets none of them; Windows' `ctrl` + `alt` for AltGr stays a Windows fact.
- Focus. X11: `FocusIn`/`FocusOut` on the top-level window. Every `FocusOut` releases held keys, including the `NotifyGrab` ones a window manager's key grab causes (releases during a grab never arrive); `focus` events are sent only for the other modes, so dragging the window does not flicker focus. Wayland: `wl_keyboard.enter`/`leave`.
- A `ChildWindow` with `keyboard` on takes focus on pointer down (`SetInputFocus`), and `HostWindow` routes its key and focus events to that child, as Win32's forwards `WM_SETFOCUS`. With `keyboard` off nothing is selected or grabbed and `setTextInput` does nothing.

### Keymaps and text

No xkbcommon: X11 does not need it, and Wayland needs only a reader for one regular format.

- X11: the server resolves the keymap. `XkbGetMap` (key types, symbols, modifier map) gives, per key, the keysym for a group and a modifier state, with virtual modifiers already bound; `XkbMapNotify` and `NewKeyboardNotify` refetch. The group is in the event's state.
- Wayland: the compositor sends the keymap as XKB text. wgz parses the canonical form libxkbcommon serialises (no includes): `xkb_keycodes`, `xkb_types`, the `interpret` lines of `xkb_compat` that bind virtual modifiers, and `xkb_symbols` with its `modifier_map`. Actions are not interpreted; the compositor tracks state and reports it.
  - Oracle: for each of a set of layouts (`us`, `us(intl)`, `de`, `fr`, `ru`, `jp`, `gr`) set on Xvfb with `setxkbmap`, the table parsed from `xkbcomp :N -` must equal the table from `XkbGetMap` on the same server. `libxkbcommon.so.0`, where present, is a second oracle loaded by the test only.
- Keysym to codepoint: the table from `keysymdef.h` (X11 licence), generated once and checked in.
- Dead keys and Compose: the locale's Compose file (`/usr/share/X11/locale/<locale>/Compose`, `~/.XCompose`, `XCOMPOSEFILE`), parsed in Zig into a sequence trie, as xkbcommon-compose does. Without the file a dead key types nothing and the next key types itself.
- `text` is produced on a press (repeats included) only while text input is on, never with `ctrl`, `alt` or `super` down, and through `input`'s existing control-character filter.

### IME

- **X11: the IME daemons' D-Bus interfaces, spoken in Zig; not XIM.** XIM in Zig would need the JIS X 0208, GB 2312 and KS C 5601 tables to decode ibus's commits (above), and Xlib's XIM is a C library on a third connection. ibus and fcitx5 are what GNOME, KDE and the CJK distributions ship, and both take keys and return UTF-8 over D-Bus, which is how GTK, Qt and SDL reach them.
  - A small D-Bus client (`EXTERNAL` auth, marshalling for the signatures used). fcitx5: `org.fcitx.Fcitx.InputMethod1`/`InputContext1` on the session bus. ibus: its private bus (`IBUS_ADDRESS`, or the address file under `~/.config/ibus/bus/`), `CreateInputContext`, `ProcessKeyEvent`, `SetCursorLocation`, `FocusIn`/`FocusOut`, signal `CommitText`. fcitx5 is tried first, then ibus.
  - Without `ChildOptions.preedit` wgz declares no preedit capability, so the daemon draws the composition and the candidates in its own window at the caret rect; this matches Win32, where the IME's composition window sits at `rect`. With it, wgz declares the preedit capability, the daemon's update-preedit signals become `InputEvent.preedit` (whole composition, UTF-8, cursor as byte range; an empty one on commit or cancel, before the commit's `text`) and the candidates stay the daemon's. Shape and ordering are in the README (Keyboard and text input).
  - While text input is on, each key goes to the daemon first. `key` events are queued at once; the text for a key waits for its answer, in order, so text never reorders. Unhandled keys take the keymap path; a daemon that does not answer within 1 s is dropped and the keymap path takes over.
  - No daemon: the keymap path alone.
  - Cancel (01M972PRB; the contract is in `input.md`): `Reset` on the input context, which both daemons have (`org.fcitx.Fcitx.InputContext1.Reset`, `org.freedesktop.IBus.InputContext.Reset`), then the clearing `preedit`. It is sent for `cancelComposition()`, and before `FocusOut` for `setTextInput(false)` and, with `ChildOptions.preedit`, for focus loss; before, because fcitx5 ignores `Reset` on a context without focus ([`inputcontext.cpp`](https://github.com/fcitx/fcitx5/blob/master/src/lib/fcitx/inputcontext.cpp)).
    - `Reset` does not promise a discard: ibus commits a commit-mode preedit while handling it and then resets the engine asynchronously, and an engine may commit in its own reset ([ibus `inputcontext.c`](https://github.com/ibus/ibus/blob/main/bus/inputcontext.c), `_ic_reset`). So after a `Reset`, `CommitText`/`CommitString` and preedit signals are dropped for `ime.cancel_discard_ms` (100, Chromium's figure for the same rule in `input_method_auralinux.cc`) or until the next key press is offered to the daemon, whichever is first. The key press ends it so that typing straight after a cancel is never lost.
    - The window opens only when a composition can exist: a `preedit` is showing, a key is unanswered, or the window has no preedit capability and cannot tell. Otherwise text the daemon commits unasked (an on-screen keyboard) right after a cancel would vanish.
    - Not used: ibus's `ClientCommitPreedit` property. It stops the daemon's own commit but not the engine's, and it changes the preedit signal to `UpdatePreeditTextWithMode`.
    - Unanswered keys keep their place: one the daemon then leaves alone still types through the keymap.
- **Wayland: `text-input-v3`** (GNOME, KDE, wlroots): `enable`, `set_cursor_rectangle`, `commit_string`. The protocol leaves preedit to the client, so `preedit_string` arrives as `InputEvent.preedit` (ruling 3; `Preedit`, `ChildOptions.preedit`, done on Win32 and the web) for the consumer to draw. text-input-v3 has no compositor-drawn fallback, so a Wayland window always delivers `preedit`, whatever the option says (ruling 5). A compositor without it (Weston, WSLg) gets the keymap path alone.

### Pointer

- X11: XInput 2.2 or later is required (`error.MissingExtension` otherwise; X.Org has had it since 2012, and both measured servers do), so there is one pointer path.
  - Mouse: id `input.legacy_mouse_id`. Touch: one id per XI2 touch id, kind `touch`, with `enter` before `down` and `leave` after `up` as on Win32 and the web. Pen: the device with a pressure valuator, `pressure` from it.
  - Wheel: scroll valuators, delta / increment in notches (fractional for touchpads), Win32 sign; the emulated button 4 to 7 events are dropped for such a device and are one notch each for a device without scroll classes (XTEST's).
  - Buttons 8 and 9 are `x1` and `x2`. The implicit grab of a button press keeps a drag delivered outside the window; `enter`/`leave` come from `XI_Enter`/`XI_Leave`, grab modes ignored.
- X3 as built (`x11_xi2.zig`):
  - `ChildWindow.create` fails with `MissingExtension` when the server has no XInput extension or one older than 2.2. It selects, for the master devices, motion, buttons, enter, leave, touch and `DeviceChanged` on its window, and `HierarchyChanged` on the root, then reads `XIQueryDevice` (again on either change event) for each source device's class: touch (direct), dependent touch (a touchpad's contacts, not pointer input), pen (a valuator labelled `Abs Pressure`) or mouse, and its scroll axes.
  - Scroll valuators are absolute counters: the delta from the axis's last value (its class's value at the start), over the increment, is the notch count. An `Enter` forgets the last values: the axes go on counting over other windows. A scroll-only motion is a `wheel` and no `move`. Button events flagged `XIPointerEmulated` and the pointer events of touch devices are dropped; buttons 4 to 7 without the flag are one notch a press.
  - Button 1 to 3, 8 and 9 are `primary`, `middle`, `secondary`, `x1`, `x2`; `down` on the first and `up` on the last. A `Leave` that arrives while a button is down is held until the `up`, and a `Leave` the server sends again at the ungrab is dropped, so a drag released outside is `up` then one `leave`. Crossings with detail Virtual or NonlinearVirtual are ignored.
  - Touch ids are the XI2 touch ids; `enter` and `down` come from `TouchBegin`, `up` and `leave` from `TouchEnd`. XI2 has no cancel for a selecting client, so none is produced. Pen ids are `0x4000_0000 | source device`.
  - A `GenericEvent` reaches `Conn.nextEvent` as `Event.generic` with a copy of the whole packet, valid until the next `nextEvent`.
  - Tests: the touch and scroll events are assembled to the protocol's layout by the test (this box has no touch device and `/dev/uinput` is root-only, so nothing could be recorded); the mouse and wheel run against Xvfb through XTEST, the old-server cases against a fake server.
- Wayland: `wl_pointer` (frames, `axis_value120` for notches, `axis` for touchpads), `wl_touch` ids, and tablet-v2 for pens when a consumer needs one. The client must set the cursor: `cursor-shape-v1` when offered, else the theme's Xcursor file read in Zig into a `wl_shm` buffer.

### Metrics, DPI, resize

- `Metrics.width`/`height` are physical pixels on both. X11 window sizes already are; `ConfigureNotify` on the child updates them.
- Hidden: an unmapped window (`UnmapNotify`; iconified under a window manager, which unmaps the top-level) is a `metrics` event of 0 x 0 at the current scale, as Win32's minimise is, so `FrameLoop` ticks without presenting; `MapNotify` publishes the last size again (a resize while hidden is kept, not reported). The child hides when it or its `HostWindow` is unmapped; a `Parent.x11` child sees only its own unmap (X sends nothing for an ancestor's). Only an unmap hides: a window never mapped (a hidden host) reports its size. Measured on Xvfb without a window manager with a second connection's `UnmapWindow`/`MapWindow`; a real iconify is in hands-on task 01M8XF5N2.
- X11 scale: `Xft.dpi` / 96 from the root's `RESOURCE_MANAGER`, 1.0 when absent, updated on its `PropertyNotify`. GNOME's and KDE's settings daemons both write it (to confirm hands-on). X11 has no per-monitor scale.
- `Metrics.refresh_ns` on X11 comes from RANDR 1.3+ (`x11_randr.zig`, on the wire like the rest): `GetScreenResourcesCurrent`, then `GetCrtcInfo` for each CRTC (pipelined), keeping the active ones' rectangle and mode; the window's centre in root coordinates (`TranslateCoordinates`) picks the CRTC, the mode gives `dot clock / (htotal * vtotal)` with the interlace flag doubling the rate and double scan halving it, and 0 means unknown (no RANDR, no clock or totals, off every CRTC). Mirrored CRTCs give the slowest, as Win32's clone mode does. Re-read: the CRTC list on `RRScreenChangeNotify` and `RRNotify` (selected on the root for the connection), the point whenever the child's position or size changes, when its `HostWindow` moves (its `ConfigureNotify`; the child has not moved inside it, so it hears nothing), and when the window is mapped again. A `Parent.x11` child hears only its own configure, so a host that moves the foreign window calls `setBounds` (the usual layout call) to have it re-read. Measured on Xvfb: one CRTC and output, mode 1024x768 with dot clock 0 and all totals 0, so unknown; a client's `CreateMode`, `AddOutputMode` and `SetCrtcConfig` give it a real one (the mode lives while that client's connection does), which the tests use. `lines_per_notch`/`chars_per_notch` stay 3: no scroll setting is read. Wheel events are `WheelUnit.notch`, including a touchpad's fractional valuator travel.
- Wayland scale: `wp_fractional_scale_v1` (n / 120) with `wp_viewporter`; else `wl_surface.preferred_buffer_scale` or the outputs' integer scale. Size is the configured logical size × scale, rounded; pointer positions are scaled the same way.
- Wayland resize: the window thread acks the `xdg_surface.configure` and publishes metrics; the swapchain the render thread makes next sets the new size at its first present. The viewport and the buffer can disagree for one frame.
- X2 as built: `ChildWindow.createSurface` (window thread) opens connection B on the display name the window was made on (a copy kept by the host and the child, so a changed `DISPLAY` does not misdirect it) with `xcb.zig`, which `dlopen`s `libxcb.so.1` (`xcb_connect`, `xcb_connection_has_error`, `xcb_poll_for_event`, `xcb_disconnect`); `pump` discards B's events. B lives until `ChildWindow.destroy`, and a second `createSurface` reuses it. No library or no server is `CreateFailed`. The port enables `VK_KHR_xcb_surface` and reads `WGPUSurfaceSourceXCBWindow`; its fake models the surface with the extent following the window and `resize_out_of_date` off, the lavapipe behaviour measured above. `x11.Conn.getImage` (`GetImage`, `ZPixmap`) reads pixels for the tests. `FrameLoop.invalidate` sets a flag the render thread takes at the top of each iteration, which owes a frame (`Tick.forced`) exactly as a reconfigure does; a damage hook that calls it makes `Expose` repaint an idle loop.
- X1 as built: `HostWindow` and its child are synchronous in `attach` and `resizeClient` (round trips until the server's answers and the requests they cause are handled, so the `metrics` event and hook call have happened when they return); a window manager that sizes the window differently is followed by `pump`. A `ChildWindow` created with `.host` registers with the host at once, and the host pumps it; its own `pump` does nothing. Requests the server rejects are errors in the connection (`Conn.last_error`; a request with a reply gets its own as `RequestFailed`, the others surface at `sync`), not events. A send cut off by the timeout closes the connection. Every wait has a timeout (10 s for the handshake and replies), so a hung server is `Timeout` and a closed socket `ConnectionClosed`; `pump` then returns false.
- X4 as built (`x11_xkb.zig`, `window.zig`, `input.keyFromEvdev` and its inverse `evdevFromKey`):
  - A keyboard child selects key and focus events on its own window and runs `XkbUseExtension`, `PerClientFlags` (detectable repeat), `SelectEvents` (`NewKeyboardNotify`, `MapNotify`) and a `GetMap` for the modifier map alone. An XKB-aware client gets no core `MappingNotify`, so the map is read again on those two events.
  - The server unlocks Caps Lock at the release of the press that found it locked (`LockMods`), not at that press, so `mods.caps` goes on at the first press and off at the second release. The client follows that; the event's own `state` corrects any other keymap on the next key.
  - `HostWindow` selects focus changes. It tracks `focused` (focus on it or inside it) and gives a keyboard child the focus when it lands on the host (`FocusIn` detail Ancestor, Inferior or Nonlinear), and a child made while the host is focused takes it at once. The child reports `focus` only for details Ancestor and Nonlinear (the window itself); `ChildWindow.takeFocus` runs on an XI2 button press or touch begin on the child. Releases made up on focus loss carry the time of the last key event.
- X5 as built (`x11_xkb.zig`, `keysym.zig`, `compose.zig`, `keysym_table.zig`, `window.zig`; `keysym.zig` and `compose.zig` import nothing X11, so the Wayland slices reuse them):
  - The one `XkbGetMap` of a keyboard child asks for the key types, key symbols and modifier map in full, and is sent again on `NewKeyboardNotify` and `MapNotify`; the new map replaces the old whole, and a sequence in progress is dropped. `Keymap.symbol(keycode, state)`: the group is bits 13 and 14 of the state (wrapped, clamped or redirected as the key's group info says), the key type's mask over the state's modifier byte picks a map entry, and a level beyond the key's width or a key without symbols is 0. The types' masks are used as the server sends them: it has already folded in the virtual modifiers (measured: `de` AltGr, Mod5, reaches the third level without the vmod table being read).
  - `keysym_table.zig` is generated from `/usr/include/X11/keysymdef.h` by `tools/gen_keysym.zig` (`zig build gen-keysym [-Dkeysymdef=path]`), with the header's licence at its top: every keysym name for Compose files, and every keysym with a `U+` comment (the `<U+...>` keypad and the `(U+...)` legacy forms too) for characters. `keysym.toCodepoint` adds the Unicode keysyms (`0x01000000` + codepoint); the control keys give their control codes, which `input.isTextCodepoint` then rejects.
  - `KeyEvent.char`: the keysym under the event's state with Control and Mod1 cleared (Mod5, AltGr, kept), through `toCodepoint`, 0 for a dead key or a non-text codepoint. The releases made up on focus loss carry it too, computed from the state the last event left.
  - `text` on a press (repeats too, after the `key` event) while `setTextInput` is on, and not with Control, Mod1 or Mod4 in the state. The keysym goes to the Compose trie first: a sequence in progress (`composing`) or a key that does not continue one (`cancelled`, which, as in xkbcommon, drops the key with the sequence) types nothing; `composed` types the result's codepoints; otherwise the keysym types itself unless it is dead. Modifier keysyms never touch a sequence. The sequence is dropped on focus loss, a keyboard change, and a press while text input is off.
  - The Compose table is read when the first key is typed (the environment is read then), the first readable of `XCOMPOSEFILE`, `~/.XCompose` and the locale's file. The locale is `LC_ALL`, `LC_CTYPE`, `LANG`, else `C`; `compose.dir` names its file (names compare without case, `utf8` is `UTF-8`), through `locale.alias` when it is not listed. Lines with modifier syntax, an unknown keysym or a malformed string are skipped and counted; a sequence that continues a shorter one replaces it, and the reverse (as xkbcommon). `include` takes `%H`, `%L`, `%S` and plain paths, 5 deep.
  - `setTextInput(enabled, caret)` stores an atomic flag, read by the next press, and does nothing without `keyboard`. (X6 added the wake and the caret.)
- X6 as built (`dbus.zig`, `ime.zig`, `window.zig`; tests `ime_tests.zig`, `window_ime_tests.zig`, the fake daemon `ime_fake.zig`):
  - `dbus.zig`: `EXTERNAL` auth (the user id in hex), little-endian marshalling for the signatures used, a connection that reads into one 64 KiB buffer (a bigger message is `TooLarge`), `unix:path=` and `unix:abstract=` addresses. Setup (connect, auth, `Hello`, `CreateInputContext`, the capability) blocks the window thread for at most `ime.timeout_ms` (1 s) in all, fcitx5 and ibus together: fcitx5 may use `ime.fcitx_budget_ms` (600 ms) of it, ibus gets what is left (at least 400 ms, more when fcitx5 failed fast); everything after is non-blocking.
  - `ime.zig` `Client`. fcitx5: the session bus (`DBUS_SESSION_BUS_ADDRESS`), service `org.fcitx.Fcitx5`, `InputMethod1.CreateInputContext(a(ss))` with `program` and `display`, then `InputContext1`: `SetCapability` (0, or Preedit and FormattedPreedit with `ChildOptions.preedit`), `FocusIn`/`FocusOut`, `SetCursorRect`, `ProcessKeyEvent(uuubu)` (X keycode), signals `CommitString` and `UpdateFormattedPreedit` (cursor a byte offset). ibus: `IBUS_ADDRESS`, else the `IBUS_ADDRESS=` line of `$XDG_CONFIG_HOME` or `~/.config` `/ibus/bus/<machine id>-<host or unix>-<display number>`; `CreateInputContext(s)`, `SetCapabilities` (focus, plus preedit text), `SetCursorLocation`, `ProcessKeyEvent(uuu)` (evdev keycode, release as state bit 30), signals `CommitText` (an `IBusText` variant) and `UpdatePreeditText` (cursor in characters, converted) and `HidePreeditText`. Both add a match rule for the context's signals. fcitx5 is tried first; a failure there (no bus, no service) goes on to ibus.
  - `ime.Ime` is the window's side, in the window thread. `sync` runs from `pump`, the focus events and each key: it connects when text input is on and the window has focus, sends `FocusIn` and the caret rectangle, and `FocusOut` when either goes (`setTextInput(false)` or focus loss), clearing a composition showing. A failed connect, or a dropped daemon, is not retried for 5 s.
  - Keys: with text on and the daemon in focus every key event, releases included, goes to it with the keysym of the keymap under the event's state; the `key` event is queued as before. A press waits in a queue (32, and a 33rd drops the daemon) for its answer; the keymap `text` of an unhandled press (or an error reply) is produced when the answer arrives, in key order, through the same Compose path as X5, with the state the key had. Commits arrive as signals in the daemon's own order and are `text` at once, which is correct because a daemon answers in order and commits before it answers. The first unanswered key older than 1 s drops the daemon: all waiting keys type through the keymap, in order, and typing continues without it.
  - The caret: `setTextInput`'s rectangle (physical pixels from the window's origin) is stored under a spin lock with a counter; the window thread adds the child's origin on the root (`TranslateCoordinates`, a new `x11.Conn.translate`) and sends it only when it differs from what was sent. The origin is looked up again after any `ConfigureNotify` the window or its host gets, so a moved top-level window is followed.
  - `setTextInput` now writes the host's eventfd (for a child of a `HostWindow`), so a call from another thread reaches the daemon on the next `wait` return. `HostWindow.wait` also polls the daemon's socket and ends at the oldest unanswered key's deadline. A child of a foreign window exposes `imeFd()` to poll beside `fd()`, and `imeTimeoutMs()` (`?u32`, null when no key waits), how long the host may block in that `poll`; `pump` drops a daemon whose deadline has passed and types the waiting keys, so a hung daemon on the last key typed does not hold its text until the next X event. It applies the state at its next `pump`.
  - Preedit (ruling 3): `ChildOptions.preedit` (needs `keyboard`) declares the capability and turns the daemon's composition signals into `InputEvent.preedit`, whole and clipped to 256 bytes, with the caret as an empty range; a commit, `setTextInput(false)` and focus loss deliver an empty one first when one is showing (on focus loss before the key releases and the `focus` event, as on Win32). Without it the capability is 0 (fcitx5) or focus only (ibus), the daemon draws, and no `preedit` event exists.
  - Not tested against a real daemon: none of fcitx5, ibus or `dbus-daemon` was available to run (only `dbus-daemon` is installed, with no IME), so the interface shapes above come from the daemons' documented interfaces and the fake mirrors them. This is on the hands-on list.
- Top-level: `WM_DELETE_WINDOW` and `_NET_WM_PING`, `_NET_WM_NAME`, `WM_CLASS`, `_NET_WM_PID`; `xdg_toplevel.close` on Wayland. A close is a request, not a destruction: `takeCloseRequest` reports it once and the host ignores it or accepts it with `close`; the same request is pushed as `InputEvent.close_request` onto the attached child's input queue (none attached: flag only), so a frame loop sees it in order and its waker wakes; `pump` returns false only once the window is destroyed (the same on Win32, where it is `WM_CLOSE`, which the host window no longer hands to `DefWindowProc`). On Wayland the same, from `xdg_toplevel.close`.

### API

`wgz.linux` (Linux, not Android), mirroring `wgz.win32` name for name; the backend is a runtime choice behind it.

```zig
pub const Backend = enum { auto, x11, wayland };
pub const Error = error{ NoDisplay, ConnectFailed, AuthFailed, MissingExtension, CreateWindowFailed }; // MissingExtension: no XKEYBOARD for `keyboard` (X4), no XI 2.2 (X3)
pub const MetricsHook = *const fn (ctx: ?*anyopaque, m: input.Metrics) void;
pub const DamageHook = *const fn (ctx: ?*anyopaque) void;
pub const ChildOptions = struct { x: i32 = 0, y: i32 = 0, width: u32 = 1, height: u32 = 1, keyboard: bool = false, preedit: bool = false }; // as Win32's, less mouse_in_pointer; preedit arrives with X6
pub const Parent = union(enum) { host: *HostWindow, x11: struct { display: ?[]const u8 = null, window: u32 } };

pub const ChildWindow = struct {
    input: input.InputQueue,
    pub fn create(alloc, parent: Parent, opts: ChildOptions) !*ChildWindow;
    pub fn destroy(self) void;
    pub fn setMetricsHook(self, hook: ?MetricsHook, ctx: ?*anyopaque) void;
    pub fn setDamageHook(self, hook: ?DamageHook, ctx: ?*anyopaque) void;
    pub fn setBounds(self, x: i32, y: i32, w: u32, h: u32) void;
    pub fn setTextInput(self, enabled: bool, caret: input.Rect) void; // any thread
    pub fn metrics(self) input.Metrics; // any thread
    pub fn createSurface(self, instance: gpu.Instance) gpu.Error!surface.Surface;
    pub fn pump(self) bool; // foreign parent only
    pub fn fd(self) std.posix.fd_t; // foreign parent only
};

pub const HostWindow = struct {
    pub fn create(alloc, title: []const u8, width: u32, height: u32, visible: bool, backend: Backend) !*HostWindow;
    pub fn destroy(self) void;
    pub fn attach(self, child: *ChildWindow) void;
    pub fn resizeClient(self, width: u32, height: u32) void;
    pub fn setTitle(self, title: []const u8) void;
    pub fn pump(self) bool; // false once destroyed; a close request does not make it false
    pub fn takeCloseRequest(self) bool; // the request, once
    pub fn close(self) void; // accept it: destroy the window, keep the object
    pub fn wait(self, timeout_ms: u32) void;
    pub fn wake(self) void; // any thread
};
```

Differences from Win32, each forced:

- The title is UTF-8. There is no `mouse_in_pointer` (process-wide Win32 state) and no `setProcessPerMonitorDpiAware`.
- `Parent.x11` is the Uno-style host: a foreign X window id. The child then opens its own connection, and the host pumps it or polls its `fd`.
- On X11 the child is a real child window of the host's. On Wayland a `HostWindow`'s child is the top-level's own surface and `attach` only records it; embedding in a foreign Wayland surface is not designed until a consumer needs it.
- `setTitle` and the damage hook have no Win32 twin yet. `wait`, `wake`, `takeCloseRequest` and `close` exist on both, with the same names and meaning.

Source: `src/linux/` (`window.zig` the API above; `x11.zig` wire, auth, requests, events; `x11_xkb.zig`, `x11_xi2.zig`; `keysym.zig`, `keysym_table.zig`, `compose.zig`, `xkb_text.zig`; `dbus.zig`, `ime.zig`; `wayland.zig`, `wayland_protocols.zig`), tests beside each, `demo_linux.zig` at the top level.

### Testing

Everything below runs in `zig build test`, on wgpu-native and on the port, and under kcov.

- Pure functions (request encoders, event and reply decoders, auth-file and Compose parsers, keymap tables, D-Bus marshalling, XI2 valuator and touch decoding) are tested on bytes, with no server. Touch and smooth scroll have no injector on a headless server, so their byte tests carry recorded events.
- X11 against a real server: each test starts its own Xvfb on a display number `xvfb.zig` picks (from 90 up, skipping any with `/tmp/.X<n>-lock`, `/tmp/.X11-unix/X<n>` or a bound `@/tmp/.X11-unix/X<n>` in `/proc/net/unix`; it never uses `-displayfd`, which takes 0 under WSLg, where X0 has a socket and no lock, so the desktop's clients would land in the test server; a server that loses a race for a number exits and the next number is tried), found on `PATH` or by `WGZ_XVFB`. Xvfb is a gate prerequisite like `python3` (ruling 4): without it the X11 tests fail with a message naming it, never skip; X1 adds it to the README. Input is injected with XTEST from the test's own Zig connection, focus set with `SetInputFocus` (Xvfb has no window manager), pixels read with `GetImage`, the scale set by writing `RESOURCE_MANAGER`, layouts by `setxkbmap`. Without Xvfb they fail, naming it (ruling 4).
  - The server runs with `-nolisten unix`: `/tmp/.X11-unix` is read-only under WSLg, where Xvfb otherwise cannot start. It listens on its abstract socket (and TCP with `-listen tcp`), so `x11.zig` tries the abstract socket before the path, as libxcb and Xlib do; the path socket is tested against a fake server.
  - The server runs with `-terminate` and `Server` holds one connection (setup finished) from `start` to `stop`, so it exits when its process dies by any path (a panic, a kill) and no Xvfb outlives its test. A connection that has not finished its setup is no client to the server, so a bare socket would not hold it.
  - The rig the tests use is `src/linux/testing.zig`, exported as `wgz.linux.testing` (`Server`, `Rig`, the environment helpers), so a dependent drives its windows the same way (XTEST, `GetImage`, `requestClose`) and need not reach wgz's connection type through a field. There is one rig: the window, frame loop, key and X11 tests all start it.
  - The tests point `DISPLAY` at their server with `setenv`. They never `unsetenv`: `std.process.spawn` reads the process's original environment block, which libc edits in place for a variable that was set at start, and an unset corrupts it. An empty `DISPLAY`, `XAUTHORITY` or `HOME` counts as unset in wgz.
- Wayland against a fake compositor in Zig, in the test binary, on a socket in a private `XDG_RUNTIME_DIR`: no real compositor can be driven, since input injection is a privileged protocol everywhere and this box has no headless compositor. The fake serves `wl_compositor`, `wl_shm`, `xdg_wm_base`, `wl_seat`, fractional-scale, viewporter and text-input-v3, scripts key, pointer, touch and IME events, and reads presented pixels out of the `wl_shm` pool. libwayland-client is the real client library in these tests.
- IME against a fake daemon in Zig: a D-Bus peer on a private socket named by `IBUS_ADDRESS` or `DBUS_SESSION_BUS_ADDRESS`, scripting handled and unhandled keys, commits and a hang.
  - Exported (01M972PRA) as `wgz.linux.testing.ime`, which is `ime_fake.zig`: `Fake`, `Options`, `Answer`, `Record`, `KeyRec`, `Flavor`, and `Env`, the guard now private to `ime_tests.zig` (`isolate(alloc)` saves the three variables and names no daemon, `use(fake)`, `restore()`). Nothing in it touches `std.testing`, so a harness executable can use it as well as a test.
  - Pointing a window at it is the environment, the way a real daemon is found, so discovery is exercised too: `DBUS_SESSION_BUS_ADDRESS` (fcitx flavour) or `IBUS_ADDRESS` (ibus flavour) set to `Fake.address()`, the other empty and `XDG_CONFIG_HOME` somewhere without an ibus address file, or a real fcitx5 on the session bus is found first. The window reads them when it first needs the daemon, at the pump after the first `setTextInput(true)` with focus, and again `ime.retry_ms` after a failure; so set them before that. The address is an abstract socket, so a child process started with the variable reaches the fake in its parent.
  - No address option on `ChildOptions`: it would be a second way in that real use never takes.
  - `emitPreedit(text, cursor)` and `Answer.preedit` take the caret as a byte offset for both flavours (the fake converts to characters for ibus), so one script serves both.
  - For the cancel: `Record.reset`, and `Options.reset_commits`, which makes `Reset` and `FocusOut` commit the composition the fake last sent, as an ibus commit-mode engine does.
  - wgz's own IME tests reach the fake only through `testing.ime`, so what is exported is what suffices.
- `frame_loop`: the frame loop tests live in `frame_loop_window_tests.zig` as functions over a window adapter; `frame_loop_win32_tests.zig` and `linux/frame_loop_tests.zig` each give them their windows, so the render thread is covered on Linux too. Each runs in both modes (`Mode.spawned`: `start`; `Mode.caller`: `run` on a thread the test starts), and `callerThread` asserts every callback runs on the thread inside `run`.
- WSLg can show the demos on the Windows desktop (`:0`, `wayland-0`) for a look, with a real keyboard and mouse; it cannot stand in for a Linux desktop.
- Hands-on only: a real GPU driver (Mesa radv or anv, NVIDIA), fcitx5 and ibus with a CJK engine (the candidate window at the caret, one commit per composition), a HiDPI and a fractional-scale display, a touchscreen and a touchpad, a window manager without a compositor, GNOME and KDE Wayland sessions.

## Slices

Each depends on 01M8R44HM. Each is done when `zig build test`, `zig build test -Dgpu-impl=port`, both `test-windows` legs, `check-style` and `tools/coverage.sh --check` pass; tests are written first.

1. **X1, wire client and windows** (01M8XF4G5).
   - `x11.zig`: display-name parsing, unix, abstract and TCP sockets, `MIT-MAGIC-COOKIE-1` from the authority file, setup, id allocation, request and reply sequencing, errors as values.
   - `HostWindow` and `ChildWindow` on X11: create, map, `attach`, `setBounds`, `resizeClient`, `setTitle`, close, `pump`, `wait`, `wake`, the metrics and damage hooks, `Xft.dpi` scale.
   - Accepts: on Xvfb, a hidden host and child report their size; `resizeClient` produces one `metrics` event and one hook call with the new size; writing `Xft.dpi: 144` produces scale 1.5; a `WM_DELETE_WINDOW` message is a close request that `takeCloseRequest` reports once and leaves the window alive, and `close` then makes `pump` false; `wake` from a second thread ends a `wait` of 10 s (well under the timeout, so a loaded machine does not flake it); an `Expose` calls the damage hook; a cookie-protected server (`xauth`) accepts the connection and a wrong cookie is `AuthFailed`; a closed socket is an error, never a hang.
2. **X2, Vulkan surface, frame loop, demo** (01M8XF4TD). Needs X1.
   - `Surface.fromXcbWindow`, connection B, `createSurface`; the port's xcb surface with its fake-driver model; `FrameLoop.invalidate`; the shared frame-loop window tests; `zig build demo-linux -- [seconds] [--inject]`.
   - Accepts: on Xvfb with lavapipe, on both implementations, configure, acquire and present succeed and `GetImage` returns the cleared colour before and after a resize; the three frame-loop tests pass on Linux; `invalidate` yields exactly one forced frame from an idle loop; `createSurface` without `libxcb.so.1` (the name overridden in the test) is `CreateFailed`; the demo runs 5 s on Xvfb and on `:0`.
3. **X3, pointer** (01M8XF4V7). Needs X1.
   - `x11_xi2.zig` and the pointer rules above.
   - Accepts: XTEST motion, the five buttons and wheel buttons arrive as `enter`, `move`, `down`/`up` with `button` and `buttons`, and `wheel` of ±1 with the Win32 sign; a drag released outside the window still gets its `up`, then `leave`; recorded touch bytes give two contacts distinct stable ids with `enter`, `down`, `up`, `leave` each; recorded scroll-valuator bytes give fractional notches and drop the emulated buttons; the Win32 multi-touch queue tests (80 contacts, undrained) pass over synthesised XI2 touch events; a server without XI 2.2 is `MissingExtension`.
4. **X4, keys and focus** (01M8XF4VQ). Needs X1.
   - `input.keyFromEvdev`, `x11_xkb.zig` (detectable repeat, modifier map), `mods`, focus, `ChildOptions.keyboard`.
   - Accepts: every `Key` has an evdev code and the table round-trips; XTEST presses give `down`/`up` with the physical key under `us` and under `fr` (the same `Key` for keycode 38); a held key gives `repeat` downs and one `up`; pressing Shift reports `shift` on its own event and releasing it clears it; Caps Lock toggles `caps`; focus loss with keys down delivers their `up`s before `focus == false`; a `NotifyGrab` focus-out releases keys and sends no `focus`; with `keyboard` off there are no key or focus events and no focus grab. These mirror the Win32 key and focus tests one for one.
5. **X5, text from the keymap** (01M8XF4ZH). Needs X4.
   - `XkbGetMap` tables, `keysym.zig`, `compose.zig`, `setTextInput` gating and its cross-thread path.
   - Also `KeyEvent.char` (01M8XMC4VQ), which X4 leaves 0 (its default): the keysym of the key for the group and modifier state, with Control (and Alt without AltGr) cleared from that state as Win32 and the DOM do, as one scalar; 0 for a non-printing key, a dead key and a multi-scalar result; set on `down`, `repeat` and `up`, and independent of `setTextInput`, so it needs no Compose or IME. Accepts: the Win32 `key char` cases under `us`, `fr` and `de` (a, A, Caps, `&`/`1`, AltGr `€`, Ctrl+`c` is `c`, Enter and arrows 0, dead circumflex 0) and the same `Key` with a different `char` per layout.
   - Accepts: with text input off no `text`; on, `a` and Shift+`a` type `a` and `A` under `us`, keycode 38 types `q` under `fr`, AltGr+`e` types `€` under `de`; `us(intl)` dead acute then `e` types `é`, and a Compose-key sequence from the system file types its result; Ctrl+`a` and Alt+`a` type nothing; control characters never arrive; a layout change mid-test is followed; `setTextInput` from another thread is safe and gates at once.
6. **X6, IME over D-Bus** (01M8XF566). Needs X5.
   - `dbus.zig`, `ime.zig` (fcitx5 and ibus), the per-key ordering rule, the caret rect.
   - Accepts, against the fake daemon speaking each of the two interfaces: a handled key produces no keymap text and the daemon's commit arrives as `text` codepoints (a CJK string, a surrogate-range codepoint); an unhandled key types through the keymap; text order equals key order when answers are delayed; the caret rect reaches the daemon in root coordinates and again when it moves; `setTextInput(false)` and focus loss send focus-out; a daemon that hangs is dropped after the timeout and typing continues; with no daemon the X5 tests pass unchanged.
7. **W1, Wayland transport, top-level, surface** (01M8XF56Q). Needs X2.
   - First step, before any design is fixed: confirm on `wayland-0` that lavapipe's Wayland WSI presents through `wl_shm` alone, and record what Mesa binds; the fake compositor must serve exactly that.
   - `wayland.zig` (the `dlopen`ed entry points, the dispatcher), `wayland_protocols.zig`, the fake compositor (serving what libdecor's plugin binds as well), `Backend`, server-side xdg-decoration or libdecor, `fromWaylandSurface`, the port's Wayland surface, xdg-shell top-level, scale and viewport, `wait`/`wake`.
   - Accepts, against the fake: configure, acquire and present succeed on both implementations and the fake reads the cleared colour from the buffer; a configure with a new size produces one `metrics` event and is acked; a fractional scale of 1.5 gives a buffer 1.5× the logical size and scale 1.5; an integer-scale-only compositor gives scale 2; `xdg_toplevel.close` is a close request, as on X11; a compositor that hangs up is an error; with xdg-decoration offered the window asks for server-side and libdecor is not loaded, and without it libdecor creates the top-level and its frame's configure sizes the window; `Backend.auto` follows the rule above for each combination of the two variables and the decoration global; without `libwayland-client.so.0` the Wayland backend is `NoDisplay` and `auto` falls back to X11. The demo runs on `wayland-0`.
8. **W2, Wayland keys and text** (01M8XF5D6). Needs W1 and X5.
   - `xkb_text.zig`, client-side repeat, `wl_keyboard` focus.
   - Accepts: the layout oracle above passes for the listed layouts; the fake's key events pass the X4 and X5 acceptance lists unchanged (same test bodies, other backend); repeat follows `repeat_info`, and rate 0 repeats nothing; a keymap replaced mid-session is followed; a malformed keymap leaves keys working and text off, with one logged warning.
9. **W3, Wayland pointer, touch, cursor** (01M8XF5DP). Needs W1.
   - Accepts: the X3 list over `wl_pointer` and `wl_touch` events from the fake, with positions scaled at 1.5; `axis_value120` of 120 is one notch and touchpad `axis` is fractional; a `wl_touch.cancel` cancels every contact; on enter the cursor is set through cursor-shape when offered and through a `wl_shm` buffer from an Xcursor file otherwise (a fixture theme directory in the test).
10. **W4, Wayland IME** (01M8XF5MP). Needs W2.
    - Accepts, against the fake's text-input-v3: `setTextInput(true, rect)` sends `enable`, the rectangle in surface coordinates and `commit`; a `commit_string` arrives as `text`; `preedit_string` arrives as `preedit` with its cursor range, and an empty one clears it; `setTextInput(false)` and focus loss send `disable`; `cancelComposition()` sends `disable`, `commit`, `enable`, the rectangle and `commit`, and delivers the clearing `preedit` (`input.md`); a compositor without the global types through the keymap.
11. **Hands-on on a Linux desktop** (01M8XF5N2). Needs X2 to X6; repeated for W1 to W4.
    - The hands-on list under Testing, each item recorded seen or not seen with the desktop, driver and IME versions, as the README's "Not yet tested" list does for Windows.

## Owner rulings (2026-12-03)

1. **Wayland slices** run after X1 to X6 and the hands-on pass (W1 needs 01M8XF5N2).
2. **Decorations on GNOME Wayland**: libdecor, `dlopen`ed (Client libraries, W1).
3. **Preedit**: `InputEvent.preedit` on every backend, its own task before W4 (01M8XMYCE; Win32 and web landed, X11 in X6, Wayland in W4).
4. **Xvfb** is a gate prerequisite (Testing, X1).
5. **Preedit where nothing else draws it** (2026-12-05): Wayland and macOS always deliver `InputEvent.preedit`; `ChildOptions.preedit` only matters where the system draws the composition (Win32, X11 daemons).
