# Input: the standalone module, key table, composition cancel, Windows fake IME, cancelled keys and pointers

Decisions for six tasks prism filed on 2026-12-06 (01M9746J7, 01M970BY31, 01M970BY3T, 01M972PRB, 01M972PRC, 01M972PRA), all built as written here. The Linux halves of the cancel and of the fake daemon's export are in `linux-window.md` (IME; Testing).

## `wgz_input`, a package of its own (01M9746J7)

- `src/input/` becomes a package: `build.zig`, `build.zig.zon` (name `wgz_input`, no dependencies), and `input.zig`, `input_queue.zig`, `sync.zig` moved there from `src/`. Its `build.zig` is `b.addModule("wgz_input", .{ .root_source_file = b.path("input.zig") })` (no target: std only, it takes the importer's) and a `test` step.
- Why a package and not a second `addModule` in the root `build.zig`: configuring the root package runs `createWgz`, which asks for the lazy wgpu-native (or Vulkan and WebGPU header) dependencies and needs `translate_c`, whichever module the dependent then takes. A package with an empty dependency list cannot reach them.
- Why wgz imports it rather than compiling the same files twice: a file in two modules of one compilation is a compile error, and prism links its wgz backend and its own Win32 backend into one program. So the root `build.zig.zon` gains `.wgz_input = .{ .path = "src/input" }`, `createWgz` adds the import, every `@import("input.zig")` and `@import("sync.zig")` under `src/` becomes `@import("wgz_input")` (`input.zig` gains `pub const sync = @import("sync.zig")`), and `wgz.input` and `wgz.sync` stay as re-exports. The root also republishes the module as `wgz_input`.
  - Measured (Zig 0.17.1, a three-package model): a dependent that names both `wgz` and `wgz/src/input` by path gets one module instance, `wgz.input.Key == wgz_input.Key`, and no duplicate-file error; a dependent that takes only the inner package's module builds without the outer `build` being called.
- Fetched by URL (prism is, and its Win32 backend imports `wgz_input`), a dependent cannot reach `src/input` by a relative path. So the root `build.zig` takes `-Dinput_only` (default false): it publishes `wgz_input` (from the nested path dependency) and returns before anything asks for a dependency, and `translate_c`, the root's one eager dependency, is lazy (`b.lazyImport` where its `Translator` is used), so an `input_only` build fetches nothing.
- Consumer rule: take `wgz_input` from the same wgz dependency instance as `wgz`. With wgz, `b.dependency("wgz", args).module("wgz_input")`; without, `b.dependency("wgz", .{ .input_only = true }).module("wgz_input")`. Never both in one compilation: two instances would put `input.zig` in two modules, a compile error. A dependent with a path to a checkout may also name `<wgz>/src/input` and take `b.dependency("wgz_input", .{}).module("wgz_input")`.
- Tests of the three files leave the wgz test binary (a test binary runs its root module's tests only), so `test`, `test-windows` and the coverage step each add a test compile of `src/input/input.zig`; the coverage include path (`./src`) and the root manifest's `paths` already cover the directory. The host tools (`key_names`, `gen_enums`) take the same file.
- Gate: a fixture package `tests/input_consumer` whose manifest names only `../../src/input`, run by `zig build test` as `tests/shader_consumer` is, native and compiled for `x86_64-windows-gnu`; `tests/shader_consumer` additionally takes `wgz_input` from its wgz dependency and asserts the type identity. `tests/input_url_consumer` names the wgz root by path (the offline stand-in for a URL) and takes `-Dinput_only`; its nested build gets a package directory under a file and a global cache of its own, so any fetch, or Zig's unpacking of a lazy package whose tarball the global cache holds, fails it.

## `Key.intl_ro` (01M970BY31)

`Key` has no `intl_ro` today, so this is a new key on every backend, not one table entry.

| | code |
|---|---|
| Win32 set-1 scan code, not extended | 0x73 |
| evdev (`KEY_RO`; X11 keycode 97) | 89 |
| DOM `code` | `IntlRo` |
| macOS virtual key (`kVK_JIS_Underscore`), for the macOS slice | 0x5E |

- It is the JIS key left of right Shift and the ABNT2 key in the same place (Chromium `dom_code_data.inc`, the same four codes).
- Appended after `numpad_equal`, so every existing ordinal, and the shim's `KEY_CODES` index of every existing key, is unchanged.
- Touches `scan_base`, `evdev_base` (the round-trip test demands a code for every named key), `KEY_CODES` in `web/wgz.js` (checked against the enum by `web-test`).
- The other JIS and ABNT keys followed, appended the same way: `intl_yen` (0x7D, evdev 124), `convert`, `non_convert`, `kana_mode` and `numpad_comma`.
- `browser_back` followed for Android's Back (`android.md`, "Input mapping"): Win32 scan 0x6A extended (`VK_BROWSER_BACK`), evdev `KEY_BACK` (158; X11 keycode 166), DOM `BrowserBack`.

## UTF-16 pairing for `WM_CHAR` (01M970BY3T)

`input.Utf16Assembler` is already the stateful fold: `push(unit) ?u21` carries a high surrogate across calls, drops unpaired halves, and is what `surface_win32.zig` feeds each `WM_CHAR` (reset with `= .{}` on `WM_KILLFOCUS`, result filtered by `isTextCodepoint`). `charFromUtf16`, which the task names, is the one-shot reader for `ToUnicodeEx` and is not the stream case. No new type: prism calls `Utf16Assembler` through `wgz_input`. Its doc comment gains the reset rule.

## Cancelling the composition (01M972PRB)

Before this, neither `setTextInput(false)` nor focus loss cancelled (Win32 detached the context, which kept its string; X11 sent `FocusOut`, on which ibus commits), and an off then on before the window thread pumps is coalesced away (one atomic flag), so no guarantee on `setTextInput(false)` could serve a consumer moving between two fields with text input on. Hence a call:

- `ChildWindow.cancelComposition()` on every backend with a window (`web.cancelComposition()` on the web). Any thread; a counter, so it is never coalesced with `setTextInput`; applied by the window thread at its next pump (Win32: the posted `WM_WGZ_TEXT_INPUT`; X11: the eventfd). Nothing without `ChildOptions.keyboard`, with text input off, or without focus.
- It discards. The IME's composition ends uncommitted, text input stays on, the IME stays attached and focused, and the caret rectangle stands.
  - Why not commit: the text would arrive after the consumer has moved its focus, in the wrong field. A consumer that wants the composing text kept inserts the text of the last `preedit` itself before the call (ibus's `ClientCommitPreedit` model).
- What the consumer receives: one empty `preedit` if a non-empty one was delivered and not yet cleared, else nothing; no `text` from the cancelled composition. A `preedit` queued before the window thread applied the call precedes the empty one, so the last event of the old composition is always the empty one.
- wgz also cancels whenever it ends the composition on its own account:
  - `setTextInput(false)`, on every window, before detaching.
- Focus loss commits (owner ruling 2026-12-06: a half-typed Hangul syllable is kept, as browsers and native edit controls do). On a window that delivers `preedit` (Win32 and X11 with `ChildOptions.preedit`; Wayland and macOS always), wgz delivers the empty `preedit`, then the composition's text as `text` (its own unclipped copy, up to `ime.max_composition_bytes` UTF-8 bytes on X11 and `Composition.max_units` UTF-16 units on Win32, where a `preedit` holds 256 bytes), then cancels the IME's composition as above so the daemon or IME cannot commit it a second time, then the key releases and `focus == false`. wgz commits from its own copy rather than asking the IME (`CPS_COMPLETE`, ibus `FocusOut`), because neither fcitx5 nor every engine commits on request, and this way the order and the text are the same on every platform.
  - Where the system draws the composition, focus loss stays the IME's business. On X11 an ibus commit-mode engine commits on `FocusOut`; that `text` is delivered even though it arrives after `focus == false`.
- Win32: `ImmNotifyIME(himc, NI_COMPOSITIONSTR, CPS_CANCEL, 0)`, then `clearPreedit`. The IME's own `WM_IME_COMPOSITION` (empty) and `WM_IME_ENDCOMPOSITION` clear it first when it sends them; either way one empty `preedit`. `CPS_CANCEL` produces no result string; an IME that makes one anyway has the `WM_IME_COMPOSITION` it sends during the call dropped, so no `WM_CHAR`. A composition that reaches the window without the focus (posted before `WM_KILLFOCUS`, or sent after it) is cancelled, not delivered.
  - The window thread clears the posted-message flag with a swap, not a store: a store can be ordered after its loads of the request, and a caller that still saw the flag set would post nothing.
- X11: `linux-window.md`, IME.
- Wayland (W4): `disable`, `commit`, `enable`, the rectangle, `commit`; text-input-v3 resets its state on `enable`. macOS: `discardMarkedText` and the clearing `preedit`, as its `setTextInput(false)` already does.
- Android (W5): `HostWindow.cancelComposition()`, and the composition is always delivered as `preedit` (`android.md`, "Window, input and lifecycle"). The connection that composed is silenced and the IME's input restarted (`InputMethodManager.restartInput`), so it forgets the composition.
- Web: `web.cancelComposition()`; the shim swallows the `compositionend` data of the composition it ended.

## A fake IME on Windows (01M972PRC)

- Not a real IME: a TSF text service or an IMM IME is a registered DLL (machine-wide registry, administrator) that the user's language list must select, and it would act on the whole desktop session.
- Not `ImmSetCompositionStringW` on the real context: it works only when the active keyboard layout is an IME that accepts it, and a test machine with a plain layout has none.
- So the fake sits in the process, on both sides of `ChildWindow`: it sends the window the messages an IME sends, and it answers the IMM calls the window makes.
- The seam: `ChildWindow.imm: *const Imm`, a table of the calls `surface_win32.zig` makes about the IME, defaulting to the system's: `getContext`, `releaseContext`, `associateContext`, `associateContextEx`, `setCompositionWindow`, `setCandidateWindow`, `getCompositionString`, `notify`, and `defProc` (`DefWindowProcW` for the `WM_IME_*` messages only). It replaces `composition_source`, which stood in for the whole of `readComposition`; with the table that function's own code (byte counts, the caret clamp, the missing-attributes case) runs against the fake.
- `wgz.win32.testing.FakeIme` (`src/win32_testing.zig`), the counterpart of `wgz.linux.testing.ime`:
  - `attach(child, .{ .result = .sent | .posted, .cancel_commits = false })` installs the table; `detach` restores the system's.
  - `compose(text, cursor, target)`: UTF-8 in, held as UTF-16 with the caret and an optional target clause as `ATTR_TARGET_CONVERTED`; sends `WM_IME_STARTCOMPOSITION` when none is open, then `WM_IME_COMPOSITION` with `GCS_COMPSTR | GCS_COMPATTR | GCS_CURSORPOS`.
  - `commit(text, next)`: `WM_IME_COMPOSITION` with `GCS_RESULTSTR`, and `GCS_COMPSTR` too when `next` continues composing (the Korean shape); else `WM_IME_ENDCOMPOSITION` after it. The result's UTF-16 units reach the window as `WM_CHAR`, from inside `defProc` (`.sent`) or posted ahead of the composition message (`.posted`): the two ways `DefWindowProc` may deliver them, which the posted `WM_WGZ_COMPOSITION` ordering exists for.
  - `cancel()`: the user's Escape: an empty `WM_IME_COMPOSITION`, then `WM_IME_ENDCOMPOSITION`.
  - `notify(CPS_CANCEL)` from the window does what `cancel()` does and is counted; with `cancel_commits` it commits the composition instead, as `commit` would, the counterpart of the Linux fake's `reset_commits`.
  - While the window has detached the context, `compose` and `commit` send nothing and return false.
  - Read back: `attached()`, `composing()`, `cancels()`, `results()` and `charsDelivered()` (result strings sent, and the `WM_CHAR` units `defProc` delivered for them), `compositionForm()` and `candidateForm()` (the caret rectangle as placed), `compositionWindowShown()` (whether `WM_IME_SETCONTEXT` reached `defProc` with `ISC_SHOWUICOMPOSITIONWINDOW`; the test sends that message itself).
  - Messages go by `SendMessageW`, so a call from another thread returns once the window thread has handled them; the fake's state is written before the send and read only inside it.
- End to end means from the window's messages to the consumer's `InputQueue`. Not covered, and still on the README's untested list: imm32 and TSF themselves, a real IME's message order, candidate placement on screen.
- wgz's own preedit tests move onto it, each in both result modes, and gain: a supplementary-plane commit (two `WM_CHAR` units, one `text`), the caret rectangle reaching both forms, attach and detach following `setTextInput`, the composition window suppressed only with `ChildOptions.preedit`, and the cancel cases above.

## `KeyEvent.cancelled` (01M9A1HX3)

- An `up` with `cancelled` true withdraws its press: the key is released, so held-key state stays right, and the app does not act on the press. A shortcut or Back that acts on release checks it.
- Android sets it from `AKEY_EVENT_FLAG_CANCELED` (`AKeyEvent_getFlags`, bit 0x20): Back pressed on a three-button navigation bar and slid off, and the release the system sends for each key down when the window loses focus. wgz's own focus-loss releases on Android are cancelled too, so the key's `up` is the same whichever comes first (the other is dropped as the `up` of a key that is not down).
- False on every other platform, whose systems have no such notion, focus-loss releases included, and on every `down`. The web shim passes no flag; `keyEventFromWeb` leaves the default.
- `debug.wgz.record_input` logs the flags with each key (`flags <f>`). Tested on the host with a synthesized cancelled `up` (`android/keys.zig`).

## Cancelled pointers on Win32 (01M9AV4Z7)

- A `WM_POINTERUP` whose `POINTER_INFO` carries `POINTER_FLAG_CANCELED` (a contact the system withdrew, such as a rejected palm) is `cancel`, not `up`, as Android maps `FLAG_CANCELED` (`android.md`, "Input mapping"): `input.phaseFromPointer`. A `cancel` is out of contact, with no buttons and pressure 0, whichever message gave it (`WM_POINTERCAPTURECHANGED` too).
- The `leave` after it is the system's own `WM_POINTERLEAVE`, which follows a touch's up whether or not it was canceled, so a touch ends in `cancel` then `leave` as on Android; a pen or mouse still in range leaves when it goes out of range, as after an up. A cancelled mouse up releases the capture its down took.
- Tested with synthesized `WM_POINTER*` messages through `ChildWindow.pointer_source` (the `GetPointerInfo` seam). Not with injected touch: measured 2026-12-08, `InjectSyntheticPointerInput` delivers an up (or update) injected with `POINTER_FLAG_CANCELED` without the flag, in-range and in-contact or not. `recordProc`, which checks the multi-touch tests against what Windows sent, reads the phase the same way, so a contact the system lifts as canceled is a `cancel` on both sides.
