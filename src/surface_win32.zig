//! Win32 child-window surface backend (Windows only).
//!
//! The host hands wgz a PARENT `HWND`. `ChildWindow` creates a child of it with wgz's own window
//! class and WndProc, wraps it in a WebGPU surface, and forwards `WM_POINTER*` (and legacy mouse,
//! when the process has not enabled mouse-in-pointer), keyboard keys, committed text and focus
//! changes into a thread-safe `InputQueue`, plus size and DPI changes as `Metrics`.
//!
//! Keyboard (opt-in with `ChildOptions.keyboard`, off by default so a UI framework hosting the surface keeps the keyboard): the window takes focus when a pointer goes down on it. Keys are identified by scan code
//! (physical position), never by virtual key. `WM_CHAR` text (typed characters and IME commits, which
//! `DefWindowProc` turns into `WM_CHAR`) is forwarded only while `setTextInput(true, ..)` is in effect.
//! The pump must call `TranslateMessage` (as `HostWindow.pump` does) or no `WM_CHAR` is ever generated.
//!
//! Threading: a `ChildWindow` must be created, resized and destroyed on the thread that pumps the
//! parent's messages (its WndProc runs there). Everything it exposes to other threads is atomic or
//! queued: `input`, `metrics()` and `setTextInput`. The GPU surface may be configured and presented from any
//! one other thread (the render thread).
//!
//! The process's DPI awareness is the host's business; wgz never changes it.
const std = @import("std");
const builtin = @import("builtin");
const input = @import("wgz_input");
const surface = @import("surface.zig");
const sync = @import("wgz_input").sync;
const gpu = @import("gpu.zig");

comptime {
    if (builtin.target.os.tag != .windows) @compileError("surface_win32 is Windows-only");
}

/// Opaque window handle.
pub const HWND = *anyopaque;
const HINSTANCE = *anyopaque;
const HANDLE = *anyopaque;
/// A window message's `WPARAM`.
pub const WPARAM = usize;
/// A window message's `LPARAM`.
pub const LPARAM = isize;
/// A window procedure's result.
pub const LRESULT = isize;
const WNDPROC = *const fn (HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;

/// `POINT`.
pub const POINT = extern struct { x: i32, y: i32 };
/// `RECT`.
pub const RECT = extern struct { left: i32, top: i32, right: i32, bottom: i32 };
const HMONITOR = *anyopaque;
const MONITORINFOEXW = extern struct { cbSize: u32 = @sizeOf(MONITORINFOEXW), rcMonitor: RECT = undefined, rcWork: RECT = undefined, dwFlags: u32 = 0, szDevice: [32]u16 = undefined };
/// `DISPLAYCONFIG_PATH_INFO` (72 bytes): source adapter LUID, id and mode index and flags (20 bytes), target adapter
/// LUID, id, mode index, output technology, rotation and scaling (28), the target's refresh rate as numerator and
/// denominator (8), scan-line ordering, availability and flags (12), then the path flags (4).
pub const DISPLAYCONFIG_PATH_INFO = extern struct {
    source_adapter: [8]u8,
    source_id: u32,
    source_mode: u32,
    source_flags: u32,
    target_head: [28]u8,
    rate_num: u32,
    rate_den: u32,
    target_tail: [12]u8,
    flags: u32,
};
/// `DISPLAYCONFIG_MODE_INFO`, opaque (64 bytes).
pub const DISPLAYCONFIG_MODE_INFO = extern struct { raw: [64]u8 align(8) };
/// `DISPLAYCONFIG_SOURCE_DEVICE_NAME`: the request header (type 1, size, adapter LUID, source id) and the GDI name.
pub const DISPLAYCONFIG_SOURCE_DEVICE_NAME = extern struct {
    type: u32 = 1,
    size: u32 = @sizeOf(DISPLAYCONFIG_SOURCE_DEVICE_NAME),
    adapter: [8]u8,
    id: u32,
    gdi_name: [32]u16 = undefined,
};
comptime {
    std.debug.assert(@sizeOf(MONITORINFOEXW) == 104 and @sizeOf(DISPLAYCONFIG_PATH_INFO) == 72);
    std.debug.assert(@sizeOf(DISPLAYCONFIG_MODE_INFO) == 64 and @sizeOf(DISPLAYCONFIG_SOURCE_DEVICE_NAME) == 84);
}
/// An IME input context handle.
pub const HIMC = *anyopaque;
const GCS_COMPSTR = input.gcs.compstr;
const GCS_CURSORPOS = input.gcs.cursorpos;
const GCS_COMPATTR = input.gcs.compattr;
const GCS_RESULTSTR = input.gcs.resultstr;
/// `COMPOSITIONFORM`: where the IME's composition window goes.
pub const COMPOSITIONFORM = extern struct { dwStyle: u32, ptCurrentPos: POINT, rcArea: RECT };
/// `CANDIDATEFORM`: where the IME's candidate window goes.
pub const CANDIDATEFORM = extern struct { dwIndex: u32, dwStyle: u32, ptCurrentPos: POINT, rcArea: RECT };
/// `ImmNotifyIME` action that changes the composition string.
pub const NI_COMPOSITIONSTR = 0x0015;
/// `ImmNotifyIME` index, with `NI_COMPOSITIONSTR`, that cancels the composition: it ends with no result string.
pub const CPS_CANCEL = 0x0004;
/// `GCS_COMPATTR` value of the clause being converted.
pub const ATTR_TARGET_CONVERTED = 0x01;

const WNDCLASSEXW = extern struct {
    cbSize: u32 = @sizeOf(WNDCLASSEXW),
    style: u32 = 0,
    lpfnWndProc: WNDPROC,
    cbClsExtra: i32 = 0,
    cbWndExtra: i32 = 0,
    hInstance: ?HINSTANCE,
    hIcon: ?*anyopaque = null,
    hCursor: ?*anyopaque = null,
    hbrBackground: ?*anyopaque = null,
    lpszMenuName: ?[*:0]const u16 = null,
    lpszClassName: [*:0]const u16,
    hIconSm: ?*anyopaque = null,
};

const MSG = extern struct {
    hwnd: ?HWND,
    message: u32,
    wParam: WPARAM,
    lParam: LPARAM,
    time: u32,
    pt: POINT,
    lPrivate: u32,
};

/// winuser.h's `POINTER_INFO`, which `GetPointerInfo` fills (the tests read it too).
pub const POINTER_INFO = extern struct {
    pointerType: u32,
    pointerId: u32,
    frameId: u32,
    pointerFlags: u32,
    sourceDevice: ?*anyopaque,
    hwndTarget: ?*anyopaque,
    ptPixelLocation: POINT,
    ptHimetricLocation: POINT,
    ptPixelLocationRaw: POINT,
    ptHimetricLocationRaw: POINT,
    dwTime: u32,
    historyCount: u32,
    InputData: i32,
    dwKeyStates: u32,
    PerformanceCount: u64,
    ButtonChangeType: u32,
};

const POINTER_PEN_INFO = extern struct {
    pointerInfo: POINTER_INFO,
    penFlags: u32,
    penMask: u32,
    pressure: u32,
    rotation: u32,
    tiltX: i32,
    tiltY: i32,
};

extern "kernel32" fn GetModuleHandleW(name: ?[*:0]const u16) callconv(.winapi) ?HINSTANCE;
extern "kernel32" fn GetLastError() callconv(.winapi) u32;
extern "user32" fn RegisterClassExW(*const WNDCLASSEXW) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(ex: u32, class: [*:0]const u16, title: ?[*:0]const u16, style: u32, x: i32, y: i32, w: i32, h: i32, parent: ?HWND, menu: ?*anyopaque, inst: ?HINSTANCE, param: ?*anyopaque) callconv(.winapi) ?HWND;
extern "user32" fn DestroyWindow(HWND) callconv(.winapi) i32;
extern "user32" fn DefWindowProcW(HWND, u32, WPARAM, LPARAM) callconv(.winapi) LRESULT;
extern "user32" fn SetWindowLongPtrW(HWND, i32, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(HWND, i32) callconv(.winapi) isize;
extern "user32" fn SetWindowPos(HWND, ?HWND, i32, i32, i32, i32, u32) callconv(.winapi) i32;
extern "user32" fn GetClientRect(HWND, *RECT) callconv(.winapi) i32;
extern "user32" fn ShowWindow(HWND, i32) callconv(.winapi) i32;
extern "user32" fn PeekMessageW(*MSG, ?HWND, u32, u32, u32) callconv(.winapi) i32;
extern "user32" fn MsgWaitForMultipleObjectsEx(count: u32, handles: ?*const HANDLE, ms: u32, mask: u32, flags: u32) callconv(.winapi) u32;
extern "kernel32" fn CreateEventW(attrs: ?*anyopaque, manual_reset: i32, initial: i32, name: ?[*:0]const u16) callconv(.winapi) ?HANDLE;
extern "kernel32" fn SetEvent(HANDLE) callconv(.winapi) i32;
extern "kernel32" fn CloseHandle(HANDLE) callconv(.winapi) i32;
extern "user32" fn TranslateMessage(*const MSG) callconv(.winapi) i32;
extern "user32" fn DispatchMessageW(*const MSG) callconv(.winapi) LRESULT;
extern "user32" fn PostQuitMessage(i32) callconv(.winapi) void;
extern "user32" fn LoadCursorW(?HINSTANCE, usize) callconv(.winapi) ?*anyopaque;
extern "user32" fn GetDpiForWindow(HWND) callconv(.winapi) u32;
extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(.winapi) i32;
extern "user32" fn MonitorFromWindow(HWND, u32) callconv(.winapi) ?HMONITOR;
extern "user32" fn GetMonitorInfoW(HMONITOR, *MONITORINFOEXW) callconv(.winapi) i32;
extern "user32" fn GetDisplayConfigBufferSizes(u32, *u32, *u32) callconv(.winapi) i32;
extern "user32" fn QueryDisplayConfig(u32, *u32, [*]DISPLAYCONFIG_PATH_INFO, *u32, [*]DISPLAYCONFIG_MODE_INFO, ?*anyopaque) callconv(.winapi) i32;
extern "user32" fn DisplayConfigGetDeviceInfo(*DISPLAYCONFIG_SOURCE_DEVICE_NAME) callconv(.winapi) i32;
/// The state of pointer `id` as of the pointer message being handled; 0 when it fails.
pub extern "user32" fn GetPointerInfo(u32, *POINTER_INFO) callconv(.winapi) i32;
extern "user32" fn GetPointerPenInfo(u32, *POINTER_PEN_INFO) callconv(.winapi) i32;
extern "user32" fn ScreenToClient(HWND, *POINT) callconv(.winapi) i32;
extern "user32" fn EnableMouseInPointer(i32) callconv(.winapi) i32;
extern "user32" fn SetCapture(HWND) callconv(.winapi) ?HWND;
extern "user32" fn ReleaseCapture() callconv(.winapi) i32;
extern "user32" fn AdjustWindowRectExForDpi(*RECT, u32, i32, u32, u32) callconv(.winapi) i32;
extern "user32" fn SetProcessDpiAwarenessContext(isize) callconv(.winapi) i32;
extern "user32" fn SetFocus(?HWND) callconv(.winapi) ?HWND;
extern "user32" fn GetFocus() callconv(.winapi) ?HWND;
extern "user32" fn GetKeyState(i32) callconv(.winapi) i16;
extern "user32" fn GetMessageTime() callconv(.winapi) i32;
extern "user32" fn MapVirtualKeyW(u32, u32) callconv(.winapi) u32;
extern "user32" fn GetKeyboardState(*[256]u8) callconv(.winapi) i32;
extern "user32" fn GetKeyboardLayout(u32) callconv(.winapi) ?*anyopaque;
extern "user32" fn ToUnicodeEx(vk: u32, scan: u32, state: *const [256]u8, buf: [*]u16, n: i32, flags: u32, hkl: ?*anyopaque) callconv(.winapi) i32;
extern "user32" fn PostMessageW(HWND, u32, WPARAM, LPARAM) callconv(.winapi) i32;
extern "imm32" fn ImmGetContext(HWND) callconv(.winapi) ?HIMC;
extern "imm32" fn ImmReleaseContext(HWND, HIMC) callconv(.winapi) i32;
extern "imm32" fn ImmSetCompositionWindow(HIMC, *const COMPOSITIONFORM) callconv(.winapi) i32;
extern "imm32" fn ImmSetCandidateWindow(HIMC, *const CANDIDATEFORM) callconv(.winapi) i32;
extern "imm32" fn ImmAssociateContext(HWND, ?HIMC) callconv(.winapi) ?HIMC;
extern "imm32" fn ImmAssociateContextEx(HWND, ?HIMC, u32) callconv(.winapi) i32;
extern "imm32" fn ImmGetCompositionStringW(HIMC, u32, ?*anyopaque, u32) callconv(.winapi) i32;
extern "imm32" fn ImmNotifyIME(HIMC, u32, u32, u32) callconv(.winapi) i32;

const WS_CHILD = 0x40000000;
const WS_VISIBLE = 0x10000000;
const WS_CLIPSIBLINGS = 0x04000000;
const WS_CLIPCHILDREN = 0x02000000;
const WS_OVERLAPPEDWINDOW = 0x00CF0000;
const GWLP_USERDATA = -21;
const SWP_NOZORDER = 0x0004;
const SWP_NOACTIVATE = 0x0010;
const SWP_NOMOVE = 0x0002;
const SW_SHOW = 5;
const PM_REMOVE = 1;
const WM_NCCREATE = 0x0081;
const WM_DESTROY = 0x0002;
const WM_SIZE = 0x0005;
const WM_ERASEBKGND = 0x0014;
const WM_QUIT = 0x0012;
const WM_CLOSE = 0x0010;
const QS_KEY = 0x0001;
const QS_MOUSEMOVE = 0x0002;
const QS_MOUSEBUTTON = 0x0004;
const QS_POSTMESSAGE = 0x0008;
const QS_TIMER = 0x0010;
const QS_PAINT = 0x0020;
const QS_SENDMESSAGE = 0x0040;
const QS_HOTKEY = 0x0080;
const QS_RAWINPUT = 0x0400;
const QS_TOUCH = 0x0800;
const QS_POINTER = 0x1000;
/// `QS_ALLINPUT` for Windows 8 and later (`_WIN32_WINNT >= 0x0602`): the older 0x04FF lacks `QS_TOUCH` and `QS_POINTER`, so
/// a `WM_POINTER` message (touch, pen, a mouse in pointer mode) would not end `HostWindow.wait`.
pub const wait_input_mask: u32 = QS_KEY | QS_MOUSEMOVE | QS_MOUSEBUTTON | QS_POSTMESSAGE | QS_TIMER | QS_PAINT | QS_SENDMESSAGE | QS_HOTKEY | QS_RAWINPUT | QS_TOUCH | QS_POINTER;
const MWMO_INPUTAVAILABLE = 0x0004;
const WM_DPICHANGED_AFTERPARENT = 0x02E3;
const WM_DPICHANGED = 0x02E0;
const WM_SETTINGCHANGE = 0x001A;
const WM_DISPLAYCHANGE = 0x007E;
const WS_POPUP = 0x80000000;
const MONITOR_DEFAULTTONEAREST = 2;
const QDC_ONLY_ACTIVE_PATHS = 2;
const SPI_GETWHEELSCROLLLINES = 0x0068;
const SPI_GETWHEELSCROLLCHARS = 0x006C;
const ERROR_CLASS_ALREADY_EXISTS = 1410;
/// Private message (window class wgz-owned): apply the text-input state on the window thread.
const WM_WGZ_TEXT_INPUT = 0x8000 + 1; // WM_APP + 1
/// Private message: deliver the composition now in the IME, after the commit that came with it (see `onImeComposition`).
const WM_WGZ_COMPOSITION = 0x8000 + 2; // WM_APP + 2
const MAPVK_VK_TO_VSC_EX = 4;
const VK_SHIFT = 0x10;
const VK_CONTROL = 0x11;
const VK_MENU = 0x12;
const VK_CAPITAL = 0x14;
const VK_LWIN = 0x5B;
const VK_RWIN = 0x5C;
/// Injected Unicode characters (`KEYEVENTF_UNICODE`) arrive as this virtual key with no scan code; they are text, not keys.
const VK_PACKET = 0xE7;
const IACE_DEFAULT = 0x10;
const CFS_POINT = 0x0002;
const CFS_EXCLUDE = 0x0080;
const IDC_ARROW = 32512;
const CW_USEDEFAULT: i32 = @bitCast(@as(u32, 0x80000000));

fn lo(l: LPARAM) i32 {
    return @as(i16, @truncate(l));
}
fn hi(l: LPARAM) i32 {
    return @as(i16, @truncate(l >> 16));
}
fn registerClass(name: [*:0]const u16, proc: WNDPROC) bool {
    const wc: WNDCLASSEXW = .{
        .lpfnWndProc = proc,
        .hInstance = GetModuleHandleW(null),
        .hCursor = LoadCursorW(null, IDC_ARROW),
        .lpszClassName = name,
    };
    if (RegisterClassExW(&wc) != 0) return true;
    return GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
}

const child_class = std.unicode.utf8ToUtf16LeStringLiteral("WgzSurfaceWindow");
const host_class = std.unicode.utf8ToUtf16LeStringLiteral("WgzHostWindow");
const settings_class = std.unicode.utf8ToUtf16LeStringLiteral("WgzSettingsWindow");

/// The system settings a `ChildWindow` reports in `input.Metrics`.
pub const System = struct {
    /// Refresh interval of the monitor the window is on, ns; 0 when unknown.
    refresh_ns: u32,
    /// `SPI_GETWHEELSCROLLLINES`.
    lines: u32,
    /// `SPI_GETWHEELSCROLLCHARS`.
    chars: u32,
};

/// Reads the settings for the window: the wheel settings (3 where the call fails) and the rate of the monitor the window
/// is on. The rate is the exact rational `refreshRate` of the active `QueryDisplayConfig` path whose source's GDI name is
/// the monitor's `szDevice` (`input.refreshNsForDevice`); any failure or no match is 0 (unknown).
/// `DwmGetCompositionTimingInfo` describes the compositor, not a chosen monitor, and `EnumDisplaySettingsW` rounds to
/// whole hertz (it agrees with this on the machine it was measured on).
pub fn readSystem(hwnd: HWND) System {
    var s: System = .{ .refresh_ns = 0, .lines = 3, .chars = 3 };
    var v: u32 = 0;
    if (SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &v, 0) != 0) s.lines = v;
    if (SystemParametersInfoW(SPI_GETWHEELSCROLLCHARS, 0, &v, 0) != 0) s.chars = v;
    const mon = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST) orelse return s;
    var mi: MONITORINFOEXW = .{};
    if (GetMonitorInfoW(mon, &mi) == 0) return s;
    var buf: [max_display_paths]input.DisplayPath = undefined;
    s.refresh_ns = input.refreshNsForDevice(activePaths(&buf), mi.szDevice);
    return s;
}

/// Most active display paths read; a machine with more reports unknown for all (never a partial list).
pub const max_display_paths = 32;

/// `ERROR_INSUFFICIENT_BUFFER`: `QueryDisplayConfig` found more paths or modes than the buffers hold (the display topology
/// changed after `GetDisplayConfigBufferSizes`).
pub const ERROR_INSUFFICIENT_BUFFER = 122;

/// Times `activePathsVia` asks for the sizes and queries again after `ERROR_INSUFFICIENT_BUFFER`, then gives up (unknown).
pub const display_query_attempts = 4;

/// The display-config calls `activePathsVia` makes; the tests stand in for them to change the topology between calls.
pub const DisplayConfigApi = struct {
    /// `GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, ...)`: path and mode counts; 0 is success.
    sizes: *const fn (np: *u32, nm: *u32) i32,
    /// `QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, ...)`: capacities in, counts out; 0 is success.
    query: *const fn (np: *u32, paths: [*]DISPLAYCONFIG_PATH_INFO, nm: *u32, modes: [*]DISPLAYCONFIG_MODE_INFO) i32,
    /// `DisplayConfigGetDeviceInfo` for a source's GDI name; 0 is success.
    name: *const fn (*DISPLAYCONFIG_SOURCE_DEVICE_NAME) i32,
};

fn sysSizes(np: *u32, nm: *u32) i32 {
    return GetDisplayConfigBufferSizes(QDC_ONLY_ACTIVE_PATHS, np, nm);
}
fn sysQuery(np: *u32, paths: [*]DISPLAYCONFIG_PATH_INFO, nm: *u32, modes: [*]DISPLAYCONFIG_MODE_INFO) i32 {
    return QueryDisplayConfig(QDC_ONLY_ACTIVE_PATHS, np, paths, nm, modes, null);
}
fn sysName(req: *DISPLAYCONFIG_SOURCE_DEVICE_NAME) i32 {
    return DisplayConfigGetDeviceInfo(req);
}

/// The active display paths (`QDC_ONLY_ACTIVE_PATHS`) into `out`; empty when the query fails or does not fit.
pub fn activePaths(out: *[max_display_paths]input.DisplayPath) []const input.DisplayPath {
    return activePathsVia(.{ .sizes = sysSizes, .query = sysQuery, .name = sysName }, out);
}

/// `activePaths` over `api`. The sizes only tell whether the topology fits: the query is given the buffers' capacities
/// (the topology may have grown since), and on `ERROR_INSUFFICIENT_BUFFER` the sizes are asked again, up to
/// `display_query_attempts` times.
pub fn activePathsVia(api: DisplayConfigApi, out: *[max_display_paths]input.DisplayPath) []const input.DisplayPath {
    var paths: [max_display_paths]DISPLAYCONFIG_PATH_INFO = undefined;
    var modes: [2 * max_display_paths]DISPLAYCONFIG_MODE_INFO = undefined;
    var np: u32 = 0;
    for (0..display_query_attempts) |_| {
        var sp: u32 = 0;
        var sm: u32 = 0;
        if (api.sizes(&sp, &sm) != 0 or sp == 0 or sp > max_display_paths or sm > 2 * max_display_paths) return out[0..0];
        np = max_display_paths;
        var nm: u32 = 2 * max_display_paths;
        const rc = api.query(&np, &paths, &nm, &modes);
        if (rc == 0) break;
        if (rc != ERROR_INSUFFICIENT_BUFFER) return out[0..0];
    } else return out[0..0];
    var n: usize = 0;
    for (paths[0..@min(np, max_display_paths)]) |p| {
        var req: DISPLAYCONFIG_SOURCE_DEVICE_NAME = .{ .adapter = p.source_adapter, .id = p.source_id };
        if (api.name(&req) != 0) continue;
        out[n] = .{ .source_name = req.gdi_name, .rate_num = p.rate_num, .rate_den = p.rate_den };
        n += 1;
    }
    return out[0..n];
}

/// Errors from window creation.
pub const Error = error{ RegisterClassFailed, CreateWindowFailed };

/// Called on the window thread whenever the client size or DPI changes.
pub const MetricsHook = *const fn (ctx: ?*anyopaque, m: input.Metrics) void;

/// Options for `ChildWindow.create`.
pub const ChildOptions = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 1,
    height: u32 = 1,
    /// Make the process deliver mouse as WM_POINTER (`EnableMouseInPointer`). This is process-wide and
    /// disables legacy mouse messages for every window of the process, so it is off by default; the
    /// legacy mouse path produces the same `PointerEvent`s (mouse id `input.legacy_mouse_id`).
    mouse_in_pointer: bool = false,
    /// Handle keyboard input: take keyboard focus when a pointer goes down, and forward keys, text and focus changes
    /// (and manage the IME for `setTextInput`). Off by default so a host UI framework that owns the keyboard (Uno, WinUI)
    /// keeps it: with `false` the window never takes focus or touches the IME and key, char and focus messages get plain
    /// `DefWindowProc` handling, as before keyboard support existed. `setTextInput` is then a no-op.
    keyboard: bool = false,
    /// Deliver the IME composition in progress as `InputEvent.preedit`, for a consumer that draws it, and suppress the
    /// IME's own composition window (the candidate window stays the IME's, placed by `setTextInput`). Off by default: the
    /// IME draws the composition and no `preedit` event is produced. Needs `keyboard`; ignored without it. It is chosen at
    /// creation, like `keyboard`, because it decides who draws for the window's life.
    preedit: bool = false,
};

/// The calls `ChildWindow` makes about the IME: the IMM functions it uses, and `DefWindowProcW` for the `WM_IME_*` messages.
/// `system` (the default) is the system's; `wgz.win32.testing.FakeIme` installs its own, so the window's IME code runs against
/// a scripted IME. Each call gets `ctx` first. Called on the window thread.
pub const Imm = struct {
    /// Passed to every call.
    ctx: ?*anyopaque = null,
    /// `ImmGetContext`.
    getContext: *const fn (ctx: ?*anyopaque, hwnd: HWND) ?HIMC,
    /// `ImmReleaseContext`.
    releaseContext: *const fn (ctx: ?*anyopaque, hwnd: HWND, himc: HIMC) i32,
    /// `ImmAssociateContext`: null detaches the window's context.
    associateContext: *const fn (ctx: ?*anyopaque, hwnd: HWND, himc: ?HIMC) ?HIMC,
    /// `ImmAssociateContextEx`: with `IACE_DEFAULT` attaches the default context again.
    associateContextEx: *const fn (ctx: ?*anyopaque, hwnd: HWND, himc: ?HIMC, flags: u32) i32,
    /// `ImmSetCompositionWindow`.
    setCompositionWindow: *const fn (ctx: ?*anyopaque, himc: HIMC, form: *const COMPOSITIONFORM) i32,
    /// `ImmSetCandidateWindow`.
    setCandidateWindow: *const fn (ctx: ?*anyopaque, himc: HIMC, form: *const CANDIDATEFORM) i32,
    /// `ImmGetCompositionStringW`: the bytes copied into `buf` (`len` bytes long), or the bytes held when `len` is 0, or the
    /// caret for `GCS_CURSORPOS`.
    getCompositionString: *const fn (ctx: ?*anyopaque, himc: HIMC, index: u32, buf: ?*anyopaque, len: u32) i32,
    /// `ImmNotifyIME`.
    notify: *const fn (ctx: ?*anyopaque, himc: HIMC, action: u32, index: u32, value: u32) i32,
    /// `DefWindowProcW`, for the `WM_IME_*` messages.
    defProc: *const fn (ctx: ?*anyopaque, hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) LRESULT,

    /// The system's IME.
    pub const system: Imm = .{
        .getContext = sys.getContext,
        .releaseContext = sys.releaseContext,
        .associateContext = sys.associateContext,
        .associateContextEx = sys.associateContextEx,
        .setCompositionWindow = sys.setCompositionWindow,
        .setCandidateWindow = sys.setCandidateWindow,
        .getCompositionString = sys.getCompositionString,
        .notify = sys.notify,
        .defProc = sys.defProc,
    };

    const sys = struct {
        fn getContext(_: ?*anyopaque, hwnd: HWND) ?HIMC {
            return ImmGetContext(hwnd);
        }
        fn releaseContext(_: ?*anyopaque, hwnd: HWND, himc: HIMC) i32 {
            return ImmReleaseContext(hwnd, himc);
        }
        fn associateContext(_: ?*anyopaque, hwnd: HWND, himc: ?HIMC) ?HIMC {
            return ImmAssociateContext(hwnd, himc);
        }
        fn associateContextEx(_: ?*anyopaque, hwnd: HWND, himc: ?HIMC, flags: u32) i32 {
            return ImmAssociateContextEx(hwnd, himc, flags);
        }
        fn setCompositionWindow(_: ?*anyopaque, himc: HIMC, form: *const COMPOSITIONFORM) i32 {
            return ImmSetCompositionWindow(himc, form);
        }
        fn setCandidateWindow(_: ?*anyopaque, himc: HIMC, form: *const CANDIDATEFORM) i32 {
            return ImmSetCandidateWindow(himc, form);
        }
        fn getCompositionString(_: ?*anyopaque, himc: HIMC, index: u32, buf: ?*anyopaque, len: u32) i32 {
            return ImmGetCompositionStringW(himc, index, buf, len);
        }
        fn notify(_: ?*anyopaque, himc: HIMC, action: u32, index: u32, value: u32) i32 {
            return ImmNotifyIME(himc, action, index, value);
        }
        fn defProc(_: ?*anyopaque, hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) LRESULT {
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        }
    };
};

/// Test support for the Win32 windows (`win32_testing.zig`): `FakeIme`, the counterpart of `wgz.linux.testing.ime`.
pub const testing = @import("win32_testing.zig");

/// The composition string the IME holds, as `ChildWindow` reads it on `WM_IME_COMPOSITION`.
pub const Composition = struct {
    /// UTF-16 units of the composition (`GCS_COMPSTR`), at most `max_units`.
    units: [max_units]u16 = undefined,
    len: usize = 0,
    /// `GCS_CURSORPOS`: the caret, in units.
    cursor: u16 = 0,
    /// `GCS_COMPATTR`: one attribute byte per unit; `len` of them.
    attrs: [max_units]u8 = undefined,

    /// Longest composition read, in UTF-16 units: a `Preedit` clips it to `input.max_preedit_bytes`, while focus loss commits
    /// all of it. A longer composition is cut here. Twice the preedit's bytes, and half the input queue, so the commit's
    /// `text` events fit.
    pub const max_units = 512;
};

/// A wgz-owned child window of a host-provided parent. Heap-allocated: the WndProc keeps a pointer to it.
pub const ChildWindow = struct {
    alloc: std.mem.Allocator,
    hwnd: HWND,
    hinstance: ?HINSTANCE,
    /// Pointer and size/DPI events, drained by the host or engine from any thread.
    input: input.InputQueue = .{},
    width_: std.atomic.Value(u32),
    height_: std.atomic.Value(u32),
    scale_bits: std.atomic.Value(u32),
    refresh_ns_: std.atomic.Value(u32) = .init(0),
    lines_: std.atomic.Value(u32) = .init(3),
    chars_: std.atomic.Value(u32) = .init(3),
    /// Where the refresh interval and wheel settings come from; `readSystem`. A seam for tests, which cannot change the
    /// machine's settings or move a window between monitors.
    system_source: *const fn (HWND) System = readSystem,
    /// Where `WM_POINTER*` messages are read (`GetPointerInfo`). A seam for tests, which cannot make the system cancel a contact.
    pointer_source: *const fn (u32, *POINTER_INFO) callconv(.winapi) i32 = GetPointerInfo,
    /// Window thread only: the monitor the window was last read on.
    monitor: ?HMONITOR = null,
    /// A hidden top-level window of the same thread: `WM_SETTINGCHANGE` and `WM_DISPLAYCHANGE` are sent to top-level windows
    /// only, and this child is not one.
    settings_hwnd: HWND = undefined,
    hook: ?MetricsHook = null,
    hook_ctx: ?*anyopaque = null,
    /// `ChildOptions.keyboard`.
    keyboard: bool,
    /// `ChildOptions.preedit`, with `keyboard`.
    preedit: bool,
    /// Window thread only: a non-empty `preedit` was delivered and no empty one has followed yet.
    preedit_active: bool = false,
    /// Window thread only: the IME's composition while a `preedit` of it shows, unclipped up to `Composition.max_units`
    /// UTF-16 units, which focus loss commits.
    composition: [Composition.max_units]u16 = undefined,
    composition_len: usize = 0,
    /// Window thread only: inside the window's own `CPS_CANCEL`, when a result the IME makes is not typed.
    cancelling: bool = false,
    /// Counts `cancelComposition` calls (any thread); the window thread cancels when it sees it move (`cancel_seen`).
    cancel_req: std.atomic.Value(u32) = .init(0),
    cancel_seen: u32 = 0,
    /// Window thread only: between `WM_SETFOCUS` and `WM_KILLFOCUS`.
    focused: bool = false,
    /// The IME the window talks to, `Imm.system` by default. A seam for tests (`testing.FakeIme`), which have no IME to
    /// compose with. Window thread only.
    imm: *const Imm = &Imm.system,
    legacy_buttons: input.Buttons = .{},
    /// Text input is on (any thread sets it; the window thread reads it for `WM_CHAR`).
    text_input_: std.atomic.Value(bool) = .init(false),
    /// Caret box last given to `setTextInput`, guarded by `caret_lock`.
    caret: input.Rect = .{},
    caret_lock: sync.SpinLock = .{},
    /// A `WM_WGZ_TEXT_INPUT` is already queued, so further `setTextInput` calls need not post another.
    apply_posted: std.atomic.Value(bool) = .init(false),
    /// Window thread only: whether the IME context is currently associated with the window.
    ime_on: bool = true,
    /// Window thread only: pairs up the UTF-16 units of `WM_CHAR`.
    utf16: input.Utf16Assembler = .{},
    /// Window thread only: keys currently down, released with `up` events when focus is lost.
    held: input.HeldKeys = .{},
    /// The keyboard layout `KeyEvent.char` is read through (an `HKL`); null, the default, is the window thread's current layout.
    /// Set it only on the window thread, between messages; the tests use it to type under a layout the machine is not set to.
    char_layout: ?*anyopaque = null,

    /// Creates the child inside `parent` (and shows it).
    pub fn create(alloc: std.mem.Allocator, parent: HWND, opts: ChildOptions) (Error || std.mem.Allocator.Error)!*ChildWindow {
        if (!registerClass(child_class, childProc)) return error.RegisterClassFailed;
        if (opts.mouse_in_pointer) _ = EnableMouseInPointer(1);
        const self = try alloc.create(ChildWindow);
        errdefer alloc.destroy(self);
        const hinst = GetModuleHandleW(null);
        self.* = .{
            .alloc = alloc,
            .hwnd = undefined,
            .hinstance = hinst,
            .keyboard = opts.keyboard,
            .preedit = opts.keyboard and opts.preedit,
            .width_ = .init(opts.width),
            .height_ = .init(opts.height),
            .scale_bits = .init(@bitCast(@as(f32, 1.0))),
        };
        self.hwnd = CreateWindowExW(0, child_class, null, WS_CHILD | WS_VISIBLE | WS_CLIPSIBLINGS | WS_CLIPCHILDREN, opts.x, opts.y, @intCast(opts.width), @intCast(opts.height), parent, null, hinst, self) orelse return error.CreateWindowFailed;
        self.scale_bits.store(@bitCast(input.scaleFromDpi(GetDpiForWindow(self.hwnd))), .release);
        _ = self.rereadSystem();
        if (!registerClass(settings_class, settingsProc)) {
            _ = DestroyWindow(self.hwnd);
            return error.RegisterClassFailed;
        }
        self.settings_hwnd = CreateWindowExW(0, settings_class, null, WS_POPUP, 0, 0, 0, 0, null, null, hinst, self) orelse {
            _ = DestroyWindow(self.hwnd);
            return error.CreateWindowFailed;
        };
        if (self.keyboard) self.applyTextInput(); // text input starts off, so the IME stays out of the way
        return self;
    }

    /// Destroys the window and frees this object. Window thread only.
    pub fn destroy(self: *ChildWindow) void {
        _ = DestroyWindow(self.settings_hwnd);
        _ = DestroyWindow(self.hwnd);
        self.alloc.destroy(self);
    }

    /// Sets the hook called (on the window thread, inside the WndProc) on size/DPI changes.
    /// Set it right after `create`, on the window thread.
    pub fn setMetricsHook(self: *ChildWindow, hook: ?MetricsHook, ctx: ?*anyopaque) void {
        self.hook = hook;
        self.hook_ctx = ctx;
    }

    /// Positions and sizes the child within its parent (physical pixels). Window thread.
    pub fn setBounds(self: *ChildWindow, x: i32, y: i32, w: u32, h: u32) void {
        _ = SetWindowPos(self.hwnd, null, x, y, @intCast(w), @intCast(h), SWP_NOZORDER | SWP_NOACTIVATE);
    }

    /// Turns text input on or off and tells the IME where the caret is (`caret`: physical pixels in client
    /// coordinates, used to place the candidate window). While on, committed characters, including IME
    /// results, arrive as `InputEvent.text`; while off, none do and the IME is detached. Call it again
    /// whenever the caret moves. Safe from any thread (typically the render thread): the state is stored
    /// atomically and the IME part is applied on the window thread through a posted message, so it takes
    /// effect once the window thread next pumps, while the gating of `text` events is immediate. A no-op unless the
    /// window was created with `ChildOptions.keyboard`.
    pub fn setTextInput(self: *ChildWindow, enabled: bool, caret: input.Rect) void {
        if (!self.keyboard) return;
        self.caret_lock.lock();
        self.caret = caret;
        self.caret_lock.unlock();
        self.text_input_.store(enabled, .release);
        if (self.apply_posted.swap(true, .acq_rel)) return;
        if (PostMessageW(self.hwnd, WM_WGZ_TEXT_INPUT, 0, 0) == 0) self.apply_posted.store(false, .release);
    }

    /// Ends the IME's composition in progress without committing it (`ImmNotifyIME` with `CPS_CANCEL`, which produces no
    /// result string) and clears a `preedit` showing with an empty one (a `preedit` queued before stays ahead of it). Text
    /// input stays on, the IME attached and the caret where it was. For a consumer whose own focus moves to another field: the
    /// text would land in the wrong one. Safe from any thread; calls are counted, never merged with `setTextInput`, and the
    /// window thread applies them (once, however many) through the posted message `setTextInput` uses. Does nothing without
    /// `ChildOptions.keyboard`, with text input off, or without the focus.
    pub fn cancelComposition(self: *ChildWindow) void {
        if (!self.keyboard) return;
        _ = self.cancel_req.fetchAdd(1, .acq_rel);
        if (self.apply_posted.swap(true, .acq_rel)) return;
        if (PostMessageW(self.hwnd, WM_WGZ_TEXT_INPUT, 0, 0) == 0) self.apply_posted.store(false, .release);
    }

    /// Latest client size and DPI (safe from any thread).
    pub fn metrics(self: *const ChildWindow) input.Metrics {
        return .{
            .width = self.width_.load(.acquire),
            .height = self.height_.load(.acquire),
            .scale = @bitCast(self.scale_bits.load(.acquire)),
            .refresh_ns = self.refresh_ns_.load(.acquire),
            .lines_per_notch = self.lines_.load(.acquire),
            .chars_per_notch = self.chars_.load(.acquire),
        };
    }

    /// Reads the refresh interval and wheel settings again (from the monitor the window is on now) and, when any differs,
    /// publishes `metrics`. The window re-reads on its own when the system announces a change, when its size or DPI
    /// changes and when a pointer event finds it on another monitor; a host that moves it between monitors with no such
    /// sign can call this. Window thread.
    pub fn refreshSystem(self: *ChildWindow) void {
        if (self.rereadSystem()) self.publish(self.metrics());
    }

    /// Stores a fresh `System` reading and the monitor it was taken on; true when it differs from the last one.
    fn rereadSystem(self: *ChildWindow) bool {
        self.monitor = MonitorFromWindow(self.hwnd, MONITOR_DEFAULTTONEAREST);
        const s = self.system_source(self.hwnd);
        const changed = s.refresh_ns != self.refresh_ns_.load(.acquire) or s.lines != self.lines_.load(.acquire) or s.chars != self.chars_.load(.acquire);
        self.refresh_ns_.store(s.refresh_ns, .release);
        self.lines_.store(s.lines, .release);
        self.chars_.store(s.chars, .release);
        return changed;
    }

    /// Re-reads when the window is on a different monitor than at the last reading.
    fn checkMonitor(self: *ChildWindow) void {
        if (MonitorFromWindow(self.hwnd, MONITOR_DEFAULTTONEAREST) != self.monitor) self.refreshSystem();
    }

    /// Creates a WebGPU surface for this window.
    pub fn createSurface(self: *const ChildWindow, instance: gpu.Instance) gpu.Error!surface.Surface {
        return surface.Surface.fromHwnd(instance, self.hinstance, self.hwnd);
    }

    fn publish(self: *ChildWindow, m: input.Metrics) void {
        self.width_.store(m.width, .release);
        self.height_.store(m.height, .release);
        self.scale_bits.store(@bitCast(m.scale), .release);
        self.refresh_ns_.store(m.refresh_ns, .release);
        self.lines_.store(m.lines_per_notch, .release);
        self.chars_.store(m.chars_per_notch, .release);
        _ = self.input.push(.{ .metrics = m });
        if (self.hook) |h| h(self.hook_ctx, m);
    }

    fn clientPoint(self: *ChildWindow, screen: POINT) POINT {
        var p = screen;
        _ = ScreenToClient(self.hwnd, &p);
        return p;
    }

    /// Window thread: attach or detach the IME (cancelling its composition first) and place its windows at the caret box, and
    /// apply `cancelComposition` calls. A cancel asked for while text input is off or the window has no focus is dropped.
    fn applyTextInput(self: *ChildWindow) void {
        const on = self.text_input_.load(.acquire);
        const req = self.cancel_req.load(.acquire);
        const cancel = req != self.cancel_seen;
        self.cancel_seen = req;
        if (on != self.ime_on) {
            if (on) {
                _ = self.imm.associateContextEx(self.imm.ctx, self.hwnd, null, IACE_DEFAULT);
            } else {
                if (self.focused) self.cancelIme();
                _ = self.imm.associateContext(self.imm.ctx, self.hwnd, null);
            }
            self.ime_on = on;
        }
        if (!on) {
            self.clearPreedit();
            return;
        }
        if (cancel and self.focused) self.cancelIme();
        self.caret_lock.lock();
        const r = self.caret;
        self.caret_lock.unlock();
        const himc = self.imm.getContext(self.imm.ctx, self.hwnd) orelse return;
        defer _ = self.imm.releaseContext(self.imm.ctx, self.hwnd, himc);
        const x: i32 = @intFromFloat(@round(r.x));
        const y: i32 = @intFromFloat(@round(r.y));
        const w: i32 = @intFromFloat(@round(r.width));
        const h: i32 = @intFromFloat(@round(r.height));
        const comp: COMPOSITIONFORM = .{ .dwStyle = CFS_POINT, .ptCurrentPos = .{ .x = x, .y = y }, .rcArea = .{ .left = 0, .top = 0, .right = 0, .bottom = 0 } };
        _ = self.imm.setCompositionWindow(self.imm.ctx, himc, &comp);
        // Candidate list below the caret line, kept off the caret box itself.
        const cand: CANDIDATEFORM = .{ .dwIndex = 0, .dwStyle = CFS_EXCLUDE, .ptCurrentPos = .{ .x = x, .y = y + h }, .rcArea = .{ .left = x, .top = y, .right = x + w, .bottom = y + h } };
        _ = self.imm.setCandidateWindow(self.imm.ctx, himc, &cand);
    }

    /// Window thread: cancels the IME's composition and clears the one the consumer sees. `CPS_CANCEL` makes no result string,
    /// but an IME may commit what it is told to cancel: the `WM_IME_COMPOSITION` messages it sends meanwhile are not passed
    /// on, so nothing is typed (`WM_IME_ENDCOMPOSITION` clears the `preedit` first when it comes; either way it is one).
    fn cancelIme(self: *ChildWindow) void {
        if (self.imm.getContext(self.imm.ctx, self.hwnd)) |himc| {
            self.cancelling = true;
            _ = self.imm.notify(self.imm.ctx, himc, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
            self.cancelling = false;
            _ = self.imm.releaseContext(self.imm.ctx, self.hwnd, himc);
        }
        self.clearPreedit();
    }

    /// Window thread: ends the composition the consumer sees, if it sees one.
    fn clearPreedit(self: *ChildWindow) void {
        if (!self.preedit_active) return;
        self.preedit_active = false;
        _ = self.input.push(.{ .preedit = .{} });
    }

    fn readComposition(self: *ChildWindow, out: *Composition) void {
        out.len = 0;
        out.cursor = 0;
        const imm = self.imm;
        const himc = imm.getContext(imm.ctx, self.hwnd) orelse return;
        defer _ = imm.releaseContext(imm.ctx, self.hwnd, himc);
        const bytes = imm.getCompositionString(imm.ctx, himc, GCS_COMPSTR, &out.units, @sizeOf(@TypeOf(out.units)));
        if (bytes <= 0) return;
        out.len = @min(@as(usize, @intCast(bytes)) / 2, Composition.max_units);
        const pos = imm.getCompositionString(imm.ctx, himc, GCS_CURSORPOS, null, 0);
        out.cursor = @intCast(std.math.clamp(pos, 0, @as(i32, @intCast(out.len))));
        const attr_bytes = imm.getCompositionString(imm.ctx, himc, GCS_COMPATTR, &out.attrs, @sizeOf(@TypeOf(out.attrs)));
        if (attr_bytes < @as(i32, @intCast(out.len))) @memset(out.attrs[0..out.len], 0);
    }

    /// Window thread: delivers the composition now in the IME as a `preedit` (an empty one clears it). Without the focus
    /// (a composition posted before `WM_KILLFOCUS`, or sent after it) the IME's composition is cancelled instead: nothing
    /// composes once `focus == false` is delivered.
    fn pushComposition(self: *ChildWindow) void {
        if (!self.text_input_.load(.acquire)) return;
        var comp: Composition = .{};
        self.readComposition(&comp);
        if (comp.len == 0) return self.clearPreedit();
        if (!self.focused) return self.cancelIme();
        const range = input.imeTargetRange(comp.attrs[0..comp.len]) orelse input.PreeditRange{ .start = comp.cursor, .end = comp.cursor };
        const p = input.Preedit.fromUtf16(comp.units[0..comp.len], range);
        self.preedit_active = !p.isEmpty();
        @memcpy(self.composition[0..comp.len], comp.units[0..comp.len]);
        self.composition_len = comp.len;
        _ = self.input.push(.{ .preedit = p });
    }

    /// `WM_IME_COMPOSITION` with `ChildOptions.preedit`: the composition string becomes a `preedit`; a result string is
    /// left to `DefWindowProc`, which turns it into `WM_CHAR`, after an empty `preedit` so nothing is composing when the
    /// text arrives. Without a result the message is not passed on, so the IME draws no composition of its own. When a
    /// message carries both, the new composition is pushed from a posted `WM_WGZ_COMPOSITION`: a `WM_CHAR` that
    /// `DefWindowProc` sends is handled before it returns, one it posts is ahead of ours in the queue, so either way the
    /// commit's text comes first.
    fn onImeComposition(self: *ChildWindow, msg: u32, wparam: WPARAM, lparam: LPARAM) LRESULT {
        const flags: u32 = @truncate(@as(usize, @bitCast(lparam)));
        var r: LRESULT = 0;
        if (flags & GCS_RESULTSTR != 0) {
            self.clearPreedit();
            r = self.imm.defProc(self.imm.ctx, self.hwnd, msg, wparam, lparam);
            if (flags & GCS_COMPSTR != 0 and PostMessageW(self.hwnd, WM_WGZ_COMPOSITION, 0, 0) != 0) return r;
        }
        if (flags & GCS_COMPSTR != 0) self.pushComposition();
        return r;
    }

    fn takeFocus(self: *ChildWindow) void {
        if (GetFocus() != self.hwnd) _ = SetFocus(self.hwnd);
    }

    fn currentMods() input.Mods {
        return .{
            .shift = GetKeyState(VK_SHIFT) < 0,
            .ctrl = GetKeyState(VK_CONTROL) < 0,
            .alt = GetKeyState(VK_MENU) < 0,
            .super = GetKeyState(VK_LWIN) < 0 or GetKeyState(VK_RWIN) < 0,
            .caps = GetKeyState(VK_CAPITAL) & 1 != 0,
        };
    }

    /// `KeyEvent.char`: what `ToUnicodeEx` makes of this key under the layout and a copy of the thread's key state, adjusted
    /// by `input.prepareCharState` (Ctrl alone dropped so Ctrl+C is `c`; AltGr kept). Flag 4 (Windows 10 1607 and later) keeps
    /// the call from touching the keyboard state: without it a dead key, or the character it composes with, would be
    /// consumed here and lost to the `WM_CHAR` that `TranslateMessage` makes next. A dead key (negative result) is 0.
    fn typedChar(self: *ChildWindow, vk: u32, scan: u8) u21 {
        const no_state_change = 4;
        var base: [256]u8 = undefined;
        if (GetKeyboardState(&base) == 0) return 0;
        const hkl = self.char_layout orelse GetKeyboardLayout(0);
        var attempt: u8 = 0;
        while (attempt < 2) : (attempt += 1) {
            var st = base;
            input.prepareCharState(&st, attempt == 1);
            var buf: [8]u16 = undefined;
            const n = ToUnicodeEx(vk, scan, &st, &buf, buf.len, no_state_change, hkl);
            if (n < 0) return 0;
            const c = input.charFromToUnicode(&buf, n);
            // Ctrl+Alt on a layout with no AltGr level types a control code or nothing: ask again without them.
            if (c != 0 or !input.hasCtrlAlt(&base)) return c;
        }
        return 0;
    }

    fn onKey(self: *ChildWindow, msg: u32, wparam: WPARAM, lparam: LPARAM) void {
        const phase = input.phaseFromKeyMessage(msg) orelse return;
        if (wparam == VK_PACKET) return;
        var scan = input.scanFromLParam(lparam);
        var ext = input.extendedFromLParam(lparam);
        if (scan == 0) {
            // Injected without a scan code: recover the physical key from the virtual key.
            const mapped = MapVirtualKeyW(@truncate(wparam), MAPVK_VK_TO_VSC_EX);
            scan = @truncate(mapped);
            ext = mapped >> 8 == 0xE0 or input.isExtendedVirtualKey(@truncate(wparam));
        }
        if (input.isFakeShift(scan, ext)) return;
        const ev: input.KeyEvent = .{
            .key = input.keyFromScan(scan, ext),
            .phase = phase,
            .repeat = input.isRepeat(phase, lparam),
            .mods = currentMods(),
            .time_ms = @bitCast(GetMessageTime()),
            .char = self.typedChar(@truncate(wparam), scan),
        };
        self.held.track(ev);
        _ = self.input.push(.{ .key = ev });
    }

    fn onChar(self: *ChildWindow, wparam: WPARAM) void {
        const cp = self.utf16.push(@truncate(wparam)) orelse return;
        if (!self.text_input_.load(.acquire) or !input.isTextCodepoint(cp)) return;
        _ = self.input.push(.{ .text = cp });
    }

    fn pushPointer(self: *ChildWindow, ev: input.PointerEvent) void {
        // A window dragged to another monitor sends the child nothing; the first contact, hover or wheel notice it.
        if (ev.phase == .down or ev.phase == .enter or ev.phase == .wheel) self.checkMonitor();
        _ = self.input.push(.{ .pointer = ev });
    }

    fn onPointer(self: *ChildWindow, msg: u32, wparam: WPARAM, lparam: LPARAM) void {
        const id: u32 = @truncate(wparam & 0xFFFF);
        var pi: POINTER_INFO = undefined;
        if (self.pointer_source(id, &pi) == 0) return;
        const kind = input.kindFromWin(pi.pointerType);
        const flags = pi.pointerFlags;
        // A canceled up (palm rejection) is `cancel`; the system's `WM_POINTERLEAVE` follows it as it follows a touch's up.
        const phase = input.phaseFromPointer(msg, flags) orelse return;
        const buttons = input.buttonsFromPointerFlags(flags);
        const in_contact = flags & input.pf.incontact != 0;
        var ev: input.PointerEvent = .{ .id = id, .kind = kind, .phase = phase, .x = 0, .y = 0, .buttons = buttons, .in_contact = in_contact, .time_ms = pi.dwTime };
        var pos = pi.ptPixelLocation;
        if (phase == .wheel) {
            // Wheel messages carry their own (screen) position and delta.
            pos = .{ .x = lo(lparam), .y = hi(lparam) };
            const wheel = input.wheelFromWin(wparam);
            if (msg == input.wm.pointerhwheel) ev.wheel_x = wheel.notches else ev.wheel_y = wheel.notches;
            ev.wheel_unit = wheel.unit;
        } else {
            ev.button = input.buttonFromChange(pi.ButtonChangeType);
        }
        const cp = self.clientPoint(pos);
        ev.x = @floatFromInt(cp.x);
        ev.y = @floatFromInt(cp.y);
        ev.pressure = if (in_contact) 1.0 else 0.0;
        if (kind == .pen) {
            var pen: POINTER_PEN_INFO = undefined;
            if (GetPointerPenInfo(id, &pen) != 0 and pen.penMask & 1 != 0) ev.pressure = @as(f32, @floatFromInt(pen.pressure)) / 1024.0;
        }
        if (kind == .mouse) {
            // A canceled up ends the press as an up does; a lost capture (`WM_POINTERCAPTURECHANGED`) has nothing to release.
            if (phase == .down) _ = SetCapture(self.hwnd) else if (msg == input.wm.pointerup and !buttons.any()) _ = ReleaseCapture();
        }
        if (phase == .cancel) {
            ev.in_contact = false;
            ev.buttons = .{};
            ev.pressure = 0;
        }
        self.pushPointer(ev);
    }

    fn onLegacyMouse(self: *ChildWindow, msg: u32, wparam: WPARAM, lparam: LPARAM) void {
        const w = input.wm;
        var ev: input.PointerEvent = .{ .id = input.legacy_mouse_id, .kind = .mouse, .phase = .move, .x = @floatFromInt(lo(lparam)), .y = @floatFromInt(hi(lparam)) };
        const was_any = self.legacy_buttons.any();
        var buttons = input.buttonsFromMouseKeys(wparam);
        switch (msg) {
            w.mousemove => {},
            w.lbuttondown, w.rbuttondown, w.mbuttondown, w.xbuttondown, w.lbuttonup, w.rbuttonup, w.mbuttonup, w.xbuttonup => {
                const down = msg == w.lbuttondown or msg == w.rbuttondown or msg == w.mbuttondown or msg == w.xbuttondown;
                ev.button = switch (msg) {
                    w.lbuttondown, w.lbuttonup => .primary,
                    w.rbuttondown, w.rbuttonup => .secondary,
                    w.mbuttondown, w.mbuttonup => .middle,
                    else => if ((wparam >> 16) & 1 != 0) .x1 else .x2,
                };
                // Keep our own state authoritative for the changed button.
                switch (ev.button) {
                    .primary => buttons.primary = down,
                    .secondary => buttons.secondary = down,
                    .middle => buttons.middle = down,
                    .x1 => buttons.x1 = down,
                    .x2 => buttons.x2 = down,
                    .none => {},
                }
                if (down and !was_any) {
                    ev.phase = .down;
                    _ = SetCapture(self.hwnd);
                } else if (!down and !buttons.any()) {
                    ev.phase = .up;
                    _ = ReleaseCapture();
                }
            },
            w.mousewheel, w.mousehwheel => {
                ev.phase = .wheel;
                const wheel = input.wheelFromWin(wparam);
                if (msg == w.mousehwheel) ev.wheel_x = wheel.notches else ev.wheel_y = wheel.notches;
                ev.wheel_unit = wheel.unit;
                // Wheel messages report screen coordinates.
                const cp = self.clientPoint(.{ .x = lo(lparam), .y = hi(lparam) });
                ev.x = @floatFromInt(cp.x);
                ev.y = @floatFromInt(cp.y);
            },
            else => return,
        }
        self.legacy_buttons = buttons;
        ev.buttons = buttons;
        ev.in_contact = buttons.any();
        ev.pressure = if (ev.in_contact) 1.0 else 0.0;
        self.pushPointer(ev);
    }
};

fn childProc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    if (msg == WM_NCCREATE) {
        const cs: *const extern struct { param: ?*anyopaque } = @ptrCast(@alignCast(@as(*const anyopaque, @ptrFromInt(@as(usize, @bitCast(lparam))))));
        _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(cs.param)));
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    const raw = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (raw == 0) return DefWindowProcW(hwnd, msg, wparam, lparam);
    const self: *ChildWindow = @ptrFromInt(@as(usize, @bitCast(raw)));
    if (!self.keyboard) switch (msg) {
        input.wm.keydown, input.wm.keyup, input.wm.syskeydown, input.wm.syskeyup, input.wm.char, input.wm.syschar, input.wm.sysdeadchar, input.wm.setfocus, input.wm.killfocus, WM_WGZ_TEXT_INPUT => return DefWindowProcW(hwnd, msg, wparam, lparam),
        else => {},
    };
    switch (msg) {
        WM_SIZE => {
            _ = self.rereadSystem();
            var m = self.metrics();
            m.width = @as(u16, @truncate(@as(usize, @bitCast(lparam))));
            m.height = @as(u16, @truncate(@as(usize, @bitCast(lparam)) >> 16));
            m.scale = input.scaleFromDpi(GetDpiForWindow(hwnd));
            self.publish(m);
            return 0;
        },
        WM_DPICHANGED_AFTERPARENT => {
            _ = self.rereadSystem();
            var m = self.metrics();
            m.scale = input.scaleFromDpi(GetDpiForWindow(hwnd));
            self.publish(m);
            return 0;
        },
        WM_ERASEBKGND => return 1,
        input.wm.keydown, input.wm.keyup => {
            self.onKey(msg, wparam, lparam);
            return 0;
        },
        input.wm.syskeydown, input.wm.syskeyup => {
            self.onKey(msg, wparam, lparam);
            // Alt+F4, the system menu and menu accelerators still need the default handling.
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        input.wm.syschar => {
            // Alt+letter is a shortcut, not text; swallowing it also stops the menu-mnemonic beep. Alt+Space opens the system menu.
            if (wparam == ' ') return DefWindowProcW(hwnd, msg, wparam, lparam);
            return 0;
        },
        input.wm.sysdeadchar => return 0,
        input.wm.char => {
            self.onChar(wparam);
            return 0;
        },
        input.wm.setfocus => {
            self.focused = true;
            self.applyTextInput(); // the IME context may have been reset while another window had focus
            _ = self.input.push(.{ .focus = true });
            return 0;
        },
        input.wm.killfocus => {
            self.utf16 = .{};
            self.focused = false;
            if (self.preedit_active) {
                // Focus loss keeps the composition: the consumer gets what it showed as text, and the IME's copy is cancelled
                // so it is not committed a second time.
                self.clearPreedit();
                var pair: input.Utf16Assembler = .{};
                for (self.composition[0..self.composition_len]) |u| if (pair.push(u)) |cp| {
                    if (self.text_input_.load(.acquire) and input.isTextCodepoint(cp)) _ = self.input.push(.{ .text = cp });
                };
                self.cancelIme();
            }
            // Keys held while focus leaves would never see their release: report it now, before the focus event.
            while (self.held.drain()) |k| _ = self.input.push(.{ .key = .{ .key = k, .phase = .up, .mods = ChildWindow.currentMods(), .time_ms = @bitCast(GetMessageTime()) } });
            _ = self.input.push(.{ .focus = false });
            return 0;
        },
        input.wm.ime_composition => {
            if (self.cancelling) return 0; // see `cancelIme`
            if (!self.preedit) return self.imm.defProc(self.imm.ctx, hwnd, msg, wparam, lparam);
            return self.onImeComposition(msg, wparam, lparam);
        },
        input.wm.ime_startcomposition => return self.imm.defProc(self.imm.ctx, hwnd, msg, wparam, lparam),
        input.wm.ime_endcomposition => {
            self.clearPreedit();
            return self.imm.defProc(self.imm.ctx, hwnd, msg, wparam, lparam);
        },
        input.wm.ime_setcontext => {
            // Hide the IME's composition window when the consumer draws the composition; the candidate window stays.
            const flags: usize = @bitCast(lparam);
            const shown: LPARAM = if (self.preedit) @bitCast(flags & ~@as(usize, input.gcs.isc_showuicompositionwindow)) else lparam;
            return self.imm.defProc(self.imm.ctx, hwnd, msg, wparam, shown);
        },
        WM_WGZ_TEXT_INPUT => {
            // A read-modify-write, not a store: a store could be ordered after the loads in `applyTextInput`, and a caller
            // that saw the flag still set would post nothing while its change went unread.
            _ = self.apply_posted.swap(false, .acq_rel);
            self.applyTextInput();
            return 0;
        },
        WM_WGZ_COMPOSITION => {
            self.pushComposition();
            return 0;
        },
        input.wm.pointerdown, input.wm.lbuttondown, input.wm.rbuttondown, input.wm.mbuttondown, input.wm.xbuttondown => {
            if (self.keyboard) self.takeFocus();
            if (msg == input.wm.pointerdown) self.onPointer(msg, wparam, lparam) else self.onLegacyMouse(msg, wparam, lparam);
            return 0;
        },
        input.wm.pointerupdate, input.wm.pointerup, input.wm.pointerenter, input.wm.pointerleave, input.wm.pointercapturechanged, input.wm.pointerwheel, input.wm.pointerhwheel => {
            self.onPointer(msg, wparam, lparam);
            return 0;
        },
        input.wm.mousemove, input.wm.lbuttonup, input.wm.rbuttonup, input.wm.mbuttonup, input.wm.xbuttonup, input.wm.mousewheel, input.wm.mousehwheel => {
            self.onLegacyMouse(msg, wparam, lparam);
            return 0;
        },
        WM_DESTROY => {
            _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// The hidden top-level window that hears the system's setting and display changes for its `ChildWindow`.
fn settingsProc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    if (msg == WM_NCCREATE) {
        const cs: *const extern struct { param: ?*anyopaque } = @ptrCast(@alignCast(@as(*const anyopaque, @ptrFromInt(@as(usize, @bitCast(lparam))))));
        _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(cs.param)));
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    const raw = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (raw == 0) return DefWindowProcW(hwnd, msg, wparam, lparam);
    const self: *ChildWindow = @ptrFromInt(@as(usize, @bitCast(raw)));
    switch (msg) {
        WM_SETTINGCHANGE, WM_DISPLAYCHANGE => {
            self.refreshSystem();
            return 0;
        },
        WM_DESTROY => {
            _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// A minimal top-level window that hosts one `ChildWindow` filling its client area. Useful for demos,
/// tests and standalone use; real hosts (Uno's `Win32NativeWindow`) provide their own parent.
pub const HostWindow = struct {
    alloc: std.mem.Allocator,
    hwnd: HWND,
    child: ?*ChildWindow = null,
    /// The window has been destroyed (`close`, or by someone else).
    closed: bool = false,
    /// The user asked it to close (`WM_CLOSE`) and `takeCloseRequest` has not yet reported that.
    close_requested: bool = false,
    /// Auto-reset event that `wake` sets and `wait` consumes.
    wake_event: HANDLE,

    /// Creates a top-level window with a client area of `width` x `height` physical pixels.
    pub fn create(alloc: std.mem.Allocator, title: [*:0]const u16, width: u32, height: u32, visible: bool) (Error || std.mem.Allocator.Error)!*HostWindow {
        if (!registerClass(host_class, hostProc)) return error.RegisterClassFailed;
        const self = try alloc.create(HostWindow);
        errdefer alloc.destroy(self);
        const event = CreateEventW(null, 0, 0, null) orelse return error.CreateWindowFailed;
        errdefer _ = CloseHandle(event);
        self.* = .{ .alloc = alloc, .hwnd = undefined, .wake_event = event };
        var r: RECT = .{ .left = 0, .top = 0, .right = @intCast(width), .bottom = @intCast(height) };
        _ = AdjustWindowRectExForDpi(&r, WS_OVERLAPPEDWINDOW, 0, 0, 96);
        self.hwnd = CreateWindowExW(0, host_class, title, WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN, CW_USEDEFAULT, CW_USEDEFAULT, r.right - r.left, r.bottom - r.top, null, null, GetModuleHandleW(null), self) orelse return error.CreateWindowFailed;
        // The pre-window rect used 96 dpi; redo it at the monitor's real DPI.
        self.resizeClient(width, height);
        if (visible) _ = ShowWindow(self.hwnd, SW_SHOW);
        return self;
    }

    /// Destroys the window (and its child) if it still exists, and frees this object.
    pub fn destroy(self: *HostWindow) void {
        self.close();
        _ = CloseHandle(self.wake_event);
        self.alloc.destroy(self);
    }

    /// Keeps `child` sized to this window's client area from now on.
    pub fn attach(self: *HostWindow, child: *ChildWindow) void {
        self.child = child;
        var r: RECT = undefined;
        _ = GetClientRect(self.hwnd, &r);
        child.setBounds(0, 0, @intCast(r.right - r.left), @intCast(r.bottom - r.top));
    }

    /// Resizes the window so its client area is `width` x `height` physical pixels.
    pub fn resizeClient(self: *HostWindow, width: u32, height: u32) void {
        var r: RECT = .{ .left = 0, .top = 0, .right = @intCast(width), .bottom = @intCast(height) };
        _ = AdjustWindowRectExForDpi(&r, WS_OVERLAPPEDWINDOW, 0, 0, GetDpiForWindow(self.hwnd));
        _ = SetWindowPos(self.hwnd, null, 0, 0, r.right - r.left, r.bottom - r.top, SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);
    }

    /// Reports, once, that the user asked the window to close (`WM_CLOSE`: the close button, Alt+F4, the system menu), and
    /// clears it; requests that arrive before it is called are one. The window is untouched: the host ignores the request
    /// (and goes on) or accepts it with `close`. Window thread, after `pump`.
    pub fn takeCloseRequest(self: *HostWindow) bool {
        const r = self.close_requested;
        self.close_requested = false;
        return r;
    }

    /// Destroys the window (and its child's window), so `pump` returns false from now on; the object lives until
    /// `destroy`. How a host accepts a close request. Does nothing once closed. Window thread.
    pub fn close(self: *HostWindow) void {
        if (!self.closed) _ = DestroyWindow(self.hwnd);
    }

    /// Dispatches pending messages without blocking; returns false once the window has been destroyed (`close`, or someone
    /// else). A close request does not make it false: see `takeCloseRequest`.
    pub fn pump(self: *HostWindow) bool {
        var msg: MSG = undefined;
        while (PeekMessageW(&msg, null, 0, 0, PM_REMOVE) != 0) {
            if (msg.message == WM_QUIT) return false;
            _ = TranslateMessage(&msg);
            _ = DispatchMessageW(&msg);
        }
        return !self.closed;
    }

    /// Blocks until there is something for `pump` to handle (a message in this thread's queue), `wake` is called, or
    /// `timeout_ms` has passed, whichever is first (`std.math.maxInt(u32)`, `INFINITE`, has no timeout). It may also return early, so
    /// loop on the condition being waited for. Window thread.
    pub fn wait(self: *HostWindow, timeout_ms: u32) void {
        _ = MsgWaitForMultipleObjectsEx(1, &self.wake_event, timeout_ms, wait_input_mask, MWMO_INPUTAVAILABLE);
    }

    /// Ends a `wait` (a later one if none is in progress; wakes before it count as one). Safe from any thread.
    pub fn wake(self: *HostWindow) void {
        _ = SetEvent(self.wake_event);
    }
};

fn hostProc(hwnd: HWND, msg: u32, wparam: WPARAM, lparam: LPARAM) callconv(.winapi) LRESULT {
    if (msg == WM_NCCREATE) {
        const cs: *const extern struct { param: ?*anyopaque } = @ptrCast(@alignCast(@as(*const anyopaque, @ptrFromInt(@as(usize, @bitCast(lparam))))));
        _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, @bitCast(@intFromPtr(cs.param)));
        return DefWindowProcW(hwnd, msg, wparam, lparam);
    }
    const raw = GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    if (raw == 0) return DefWindowProcW(hwnd, msg, wparam, lparam);
    const self: *HostWindow = @ptrFromInt(@as(usize, @bitCast(raw)));
    switch (msg) {
        WM_SIZE => {
            if (self.child) |ch| ch.setBounds(0, 0, @as(u16, @truncate(@as(usize, @bitCast(lparam)))), @as(u16, @truncate(@as(usize, @bitCast(lparam)) >> 16)));
            return 0;
        },
        input.wm.setfocus => {
            // Keyboard focus belongs to the wgz child, which reports it.
            if (self.child) |ch| if (ch.keyboard) {
                _ = SetFocus(ch.hwnd);
                return 0;
            };
            return DefWindowProcW(hwnd, msg, wparam, lparam);
        },
        WM_CLOSE => {
            // The host decides: `HostWindow.close` (or `destroy`) is what destroys the window.
            self.close_requested = true;
            if (self.child) |ch| _ = ch.input.push(.close_request);
            return 0;
        },
        WM_DESTROY => {
            self.closed = true;
            _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
            PostQuitMessage(0);
            return 0;
        },
        else => return DefWindowProcW(hwnd, msg, wparam, lparam),
    }
}

/// Opts the process into per-monitor-v2 DPI awareness (host responsibility; here for demos and tests).
pub fn setProcessPerMonitorDpiAware() void {
    _ = SetProcessDpiAwarenessContext(-4);
}
