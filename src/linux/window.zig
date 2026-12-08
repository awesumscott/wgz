//! Linux windows: the counterpart of `surface_win32.zig` (`wgz.win32`), with the same `HostWindow` and `ChildWindow`, built
//! on the X11 wire client of `x11.zig` (see `docs/design/linux-window.md`). Every window call, `pump`, `wait`, the metrics
//! and damage hooks and the destructors belong to the one thread that created the windows (the window thread); `metrics`,
//! `wake` and the input queue are safe from any thread.
//!
//! Keys come from the keycode alone (`Key`), the character a press types from the server's keymap (`KeyEvent.char`; `text` events
//! from it too, through Compose and dead keys, while `setTextInput` is on): `x11_xkb.zig` reads the keymap, `keysym.zig` and
//! `compose.zig` turn keysyms into text.
//!
//! Pointer input (mouse, wheel, touch, pen) comes from XInput 2.2, which the server must have (`MissingExtension`
//! otherwise); `x11_xi2.zig` turns its events into `input.PointerEvent`s in the child's queue, under the contract Win32's
//! windows meet.
//!
//! Metrics: `refresh_ns` is the refresh interval of the RANDR CRTC under the window's centre (0 when unknown: no RANDR, an
//! output without a rate, a window off every output), read again when the window moves or resizes and on RANDR's change events.
//! `width` and `height` are the child's size in physical pixels, `scale` is `Xft.dpi` / 96 from the root window's
//! `RESOURCE_MANAGER` (1 when it sets none), followed as that property changes. `lines_per_notch` is KDE's `WheelScrollLines`
//! (`wheel.zig`), read at creation and by `refreshSystem`; `chars_per_notch` and any desktop without the setting are 3. An unmapped (iconified) window, or one whose host
//! is unmapped, has 0 x 0 metrics, as a minimised Win32 window does, until it is mapped again.
const std = @import("std");
const linux = std.os.linux;
const input = @import("wgz_input");
const x11 = @import("x11.zig");
const x11_xkb = @import("x11_xkb.zig");
const keysym = @import("keysym.zig");
const compose = @import("compose.zig");
const xcb = @import("xcb.zig");
const gpu = @import("../gpu.zig");
const surface = @import("../surface.zig");
const xi2 = @import("x11_xi2.zig");
const randr = @import("x11_randr.zig");
const ime_mod = @import("ime.zig");
const sync = @import("wgz_input").sync;
pub const wheel = @import("wheel.zig");

/// X11 test support for tests of programs that use these windows: an Xvfb of the test's own, XTEST input, `GetImage` pixels and
/// close requests (see `testing.zig`).
pub const testing = @import("testing.zig");

/// Which windowing system a `HostWindow` uses.
pub const Backend = enum {
    /// X11 (until the Wayland backend exists, and after it where Wayland is not available).
    auto,
    x11,
    /// Not built yet: `HostWindow.create` fails with `NoDisplay`.
    wayland,
};

/// Errors from window creation.
pub const Error = error{
    /// No usable display: `DISPLAY` is unset or malformed, or the backend does not exist.
    NoDisplay,
    /// The display's server could not be reached or stopped answering during setup.
    ConnectFailed,
    /// The server refused the connection's authorisation cookie.
    AuthFailed,
    /// The server lacks XInput 2.2, which pointer input needs, or XKEYBOARD, which `ChildOptions.keyboard` needs.
    MissingExtension,
    CreateWindowFailed,
};

/// Called on the window thread whenever the client size or scale changes.
pub const MetricsHook = *const fn (ctx: ?*anyopaque, m: input.Metrics) void;

/// Called on the window thread when the window's contents were damaged and must be drawn again: an X server without a
/// compositor discards a window's contents when it is covered, moved or unmapped, and says so with `Expose`.
pub const DamageHook = *const fn (ctx: ?*anyopaque) void;

/// Options for `ChildWindow.create`.
pub const ChildOptions = struct {
    x: i32 = 0,
    y: i32 = 0,
    width: u32 = 1,
    height: u32 = 1,
    /// Report keys and focus, and take keyboard focus when a pointer goes down (`ChildWindow.takeFocus`). Off by default so a host
    /// UI framework that owns the keyboard keeps it: with `false` the window selects no key or focus events, never touches the
    /// input focus, and `setTextInput` does nothing.
    keyboard: bool = false,
    /// Report the IME's composition as `preedit` events (needs `keyboard`) and declare the preedit capability to the daemon, so
    /// the application draws the composition; off, the daemon draws it itself at the `setTextInput` rectangle. Fixed for the
    /// window's life.
    preedit: bool = false,
    /// Where the wheel settings come from (`wheel.read`: KDE's `kdeglobals`). A seam for tests, which must not depend on the
    /// machine's config files.
    wheel_source: *const fn (std.mem.Allocator) wheel.Wheel = wheel.read,
};

/// What a keyboard child selects beyond the window's own events.
const key_mask = x11.mask.key_press | x11.mask.key_release | x11.mask.focus_change;

/// What creating a window can fail with.
const CreateError = Error || std.mem.Allocator.Error;

/// What a `ChildWindow` lives in.
pub const Parent = union(enum) {
    /// A `HostWindow` of this process: the child is a child window on the host's connection.
    host: *HostWindow,
    /// A window some other client made, such as a UI framework's: the child opens a connection of its own to `display`
    /// (null reads `DISPLAY`), which the host pumps (`ChildWindow.pump`) or polls (`ChildWindow.fd`).
    x11: struct { display: ?[]const u8 = null, window: u32 },
};

fn mapConnectError(e: x11.Error) CreateError {
    return switch (e) {
        error.BadDisplay => error.NoDisplay,
        error.AuthFailed => error.AuthFailed,
        error.OutOfMemory => error.OutOfMemory,
        else => error.ConnectFailed,
    };
}

/// What a failed request during window creation means: memory, a server without XInput 2.2, or the window could not be made.
fn creationFailed(e: xi2.Error) CreateError {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.MissingExtension => error.MissingExtension,
        else => error.CreateWindowFailed,
    };
}

/// The scale `Xft.dpi` gives: dpi / 96, or 1 when the root window's `RESOURCE_MANAGER` sets none.
fn readScale(conn: *x11.Conn) x11.Error!f32 {
    const p = try conn.property(conn.setup.root, x11.atom.RESOURCE_MANAGER);
    defer conn.alloc.free(p.value);
    return if (x11.xftDpi(p.value)) |dpi| dpi / 96.0 else 1.0;
}

/// A wgz-owned child window of a host-provided parent. Heap-allocated: the host keeps a pointer to it.
pub const ChildWindow = struct {
    alloc: std.mem.Allocator,
    /// The host's connection, or this child's own (`owns_conn`).
    conn: *x11.Conn,
    owns_conn: bool,
    /// The X window id.
    window: u32,
    host: ?*HostWindow,
    /// Size and scale events, drained by the host or engine from any thread.
    input: input.InputQueue = .{},
    width_: std.atomic.Value(u32),
    height_: std.atomic.Value(u32),
    /// The client size the server last gave, which `width_` and `height_` hold except while the window is hidden (0 then).
    size_w: u32,
    size_h: u32,
    /// This window was unmapped (`UnmapNotify`), or its host was: either hides it (`hidden`).
    self_unmapped: bool = false,
    host_unmapped: bool = false,
    scale_bits: std.atomic.Value(u32),
    refresh_ns_: std.atomic.Value(u32) = .init(0),
    lines_: std.atomic.Value(u32) = .init(3),
    chars_: std.atomic.Value(u32) = .init(3),
    /// `ChildOptions.wheel_source`.
    wheel_source: *const fn (std.mem.Allocator) wheel.Wheel = wheel.read,
    /// RANDR, for `refresh_ns_`; null when the server has none.
    randr: ?randr.Randr = null,
    /// Where the window was last seen, in its parent's coordinates, to tell a move.
    pos_x: i16 = 0,
    pos_y: i16 = 0,
    hook: ?MetricsHook = null,
    hook_ctx: ?*anyopaque = null,
    damage_hook: ?DamageHook = null,
    damage_ctx: ?*anyopaque = null,
    /// The connection was lost or the window destroyed.
    closed: bool = false,
    /// `ChildOptions.keyboard`: fixed at creation, so any thread may read it.
    keyboard: bool,
    /// Key and focus handling (`ChildOptions.keyboard`); null when off.
    xkb: ?x11_xkb.Xkb = null,
    /// `setTextInput`: whether key presses type `text` events. Any thread.
    text_on: std.atomic.Value(bool) = .init(false),
    /// `setTextInput`'s caret rectangle and a counter that says it was set (any thread, under `caret_lock`).
    caret: input.Rect = .{},
    caret_gen: u32 = 0,
    caret_lock: sync.SpinLock = .{},
    /// Counts `cancelComposition` calls (any thread); the window thread cancels when it sees it move.
    cancel_gen: std.atomic.Value(u32) = .init(0),
    /// The window has the keyboard focus (window thread).
    has_focus: bool = false,
    /// The input method daemon connection and the keys offered to it (window thread).
    ime: ime_mod.Ime,
    /// Compose sequences from the locale's file, read when the first key is typed (`compose_tried`); null without one.
    compose: ?compose.Table = null,
    compose_tried: bool = false,
    /// Where the Compose sequence in progress stands (window thread).
    compose_state: compose.State = .{},
    /// The `state` of the last key event, which the releases made up on focus loss take their group from.
    last_state: u16 = 0,
    /// Window thread only: keys currently down, released with `up` events when focus is lost.
    held: input.HeldKeys = .{},
    /// Server time of the last key event, which the releases made up on focus loss carry.
    key_time: u32 = 0,
    /// The display name the surface's own connection opens (a copy; null reads `DISPLAY`).
    display: ?[:0]u8 = null,
    /// The connection made for Vulkan by `createSurface`.
    surface_conn: ?xcb.Connection = null,
    /// XInput 2: turns the server's pointer events into `input`'s.
    xi: xi2.Pointer = undefined,

    /// Creates the child inside `parent` and shows it.
    pub fn create(alloc: std.mem.Allocator, parent: Parent, opts: ChildOptions) (Error || std.mem.Allocator.Error)!*ChildWindow {
        const self = try alloc.create(ChildWindow);
        errdefer alloc.destroy(self);
        var host: ?*HostWindow = null;
        var parent_id: u32 = undefined;
        var conn: *x11.Conn = undefined;
        var owns = false;
        var display: ?[:0]u8 = null;
        errdefer if (display) |d| alloc.free(d);
        switch (parent) {
            .host => |h| {
                host = h;
                conn = &h.conn;
                parent_id = h.window;
                if (h.display) |d| display = try alloc.dupeSentinel(u8, d, 0);
            },
            .x11 => |p| {
                // The name the window is made on, `DISPLAY` as it is now when none is given, for the surface's connection.
                if (p.display orelse getenv("DISPLAY")) |d| display = try alloc.dupeSentinel(u8, d, 0);
                conn = try alloc.create(x11.Conn);
                errdefer alloc.destroy(conn);
                conn.* = x11.Conn.connect(alloc, .{ .display = p.display }) catch |e| return mapConnectError(e);
                owns = true;
                parent_id = p.window;
            },
        }
        errdefer if (owns) {
            conn.deinit();
            alloc.destroy(conn);
        };
        self.* = .{
            .alloc = alloc,
            .conn = conn,
            .owns_conn = owns,
            .window = conn.allocId() catch |e| return creationFailed(e),
            .host = host,
            .keyboard = opts.keyboard,
            .ime = .{ .alloc = alloc, .want_preedit = opts.keyboard and opts.preedit },
            .display = display,
            .width_ = .init(if (host) |h| if (h.unmapped) 0 else opts.width else opts.width),
            .height_ = .init(if (host) |h| if (h.unmapped) 0 else opts.height else opts.height),
            .size_w = opts.width,
            .size_h = opts.height,
            .host_unmapped = if (host) |h| h.unmapped else false,
            .scale_bits = .init(@bitCast(@as(f32, 1.0))),
        };
        self.open(parent_id, opts) catch |e| return creationFailed(e);
        if (host) |h| {
            h.child = self;
            if (opts.keyboard and h.focused) self.takeFocus();
        }
        return self;
    }

    /// Makes and maps the window, selects the root's property changes, the pointer events and (with `keyboard`) the key
    /// setup, waits for the server and reads the scale. A server without XInput 2.2, or without XKEYBOARD for `keyboard`, is
    /// `MissingExtension`.
    fn open(self: *ChildWindow, parent_id: u32, opts: ChildOptions) xi2.Error!void {
        const conn = self.conn;
        try conn.createWindow(.{
            .id = self.window,
            .parent = parent_id,
            .x = clampI16(opts.x),
            .y = clampI16(opts.y),
            .width = clampU16(opts.width),
            .height = clampU16(opts.height),
            .attrs = .{ .background_pixmap = 0, .event_mask = x11.mask.exposure | x11.mask.structure_notify | if (opts.keyboard) key_mask else 0 },
        });
        // A window the server was told to make must not outlive a failed `create` on a connection that goes on.
        errdefer if (!self.owns_conn) {
            conn.destroyWindow(self.window) catch {};
            conn.flush() catch {};
        };
        try conn.mapWindow(self.window);
        try conn.changeWindowAttributes(conn.setup.root, .{ .event_mask = x11.mask.property_change });
        try conn.sync();
        self.xi = try xi2.Pointer.init(conn, self.window);
        self.scale_bits.store(@bitCast(try readScale(conn)), .release);
        self.pos_x = clampI16(opts.x);
        self.pos_y = clampI16(opts.y);
        self.randr = try randr.Randr.init(conn);
        self.refresh_ns_.store(self.displayRefresh(), .release);
        self.wheel_source = opts.wheel_source;
        const w = self.wheel_source(self.alloc);
        self.lines_.store(w.lines, .release);
        self.chars_.store(w.chars, .release);
        if (opts.keyboard) self.xkb = try x11_xkb.Xkb.init(conn); // last, so nothing after it can fail and leak its keymap
    }

    /// Destroys the window and frees this object. Window thread only, before the host it lives in.
    pub fn destroy(self: *ChildWindow) void {
        self.conn.destroyWindow(self.window) catch {};
        self.conn.flush() catch {};
        if (self.host) |h| if (h.child == self) {
            h.child = null;
        };
        if (self.surface_conn) |*b| b.close();
        self.ime.deinit();
        if (self.xkb) |*x| x.deinit(self.conn.alloc);
        if (self.compose) |*t| t.deinit(self.alloc);
        if (self.display) |d| self.alloc.free(d);
        if (self.owns_conn) {
            self.conn.deinit();
            self.alloc.destroy(self.conn);
        }
        self.alloc.destroy(self);
    }

    /// Makes the Vulkan surface of this window. The driver presents through a second connection to the server that this child
    /// opens with `libxcb.so.1`, `dlopen`ed (`CreateFailed` without it, or when the server cannot be reached); the window
    /// already exists on the server, `create` having waited for it. Window thread. Release the surface before `destroy`; the
    /// connection lives as long as the child, and a second call reuses it.
    pub fn createSurface(self: *ChildWindow, instance: gpu.Instance) gpu.Error!surface.Surface {
        if (self.surface_conn == null) {
            self.surface_conn = xcb.Connection.open(if (self.display) |d| d.ptr else null) catch return error.CreateFailed;
        }
        return surface.Surface.fromXcbWindow(instance, self.surface_conn.?.conn, self.window);
    }

    /// Sets the hook called (on the window thread) on size and scale changes. Set it right after `create`, on the window thread.
    pub fn setMetricsHook(self: *ChildWindow, hook: ?MetricsHook, ctx: ?*anyopaque) void {
        self.hook = hook;
        self.hook_ctx = ctx;
    }

    /// Sets the hook called (on the window thread) when the window needs drawing again (`DamageHook`). Set it right after
    /// `create`, on the window thread.
    pub fn setDamageHook(self: *ChildWindow, hook: ?DamageHook, ctx: ?*anyopaque) void {
        self.damage_hook = hook;
        self.damage_ctx = ctx;
    }

    /// Positions and sizes the child within its parent (physical pixels). Window thread. The new size arrives as a `metrics`
    /// event once the server has applied it (the next `pump`).
    pub fn setBounds(self: *ChildWindow, x: i32, y: i32, w: u32, h: u32) void {
        self.conn.configureWindow(self.window, .{ .x = x, .y = y, .width = @max(w, 1), .height = @max(h, 1) }) catch {};
        self.conn.flush() catch {};
    }

    /// Latest client size and scale (safe from any thread). The size is 0 x 0 while the window is hidden: unmapped, or its host
    /// is (an iconified window, as a minimised one on Win32); it comes back when it is mapped again.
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

    /// Reads the wheel settings again and, when they differ, publishes `metrics`. They are read when the window is created and
    /// here only: Linux has no change notice for them, so a host that wants to follow the desktop's setting calls this (say
    /// when the window gains focus). Window thread.
    pub fn refreshSystem(self: *ChildWindow) void {
        const w = self.wheel_source(self.alloc);
        var m = self.metrics();
        if (w.lines == m.lines_per_notch and w.chars == m.chars_per_notch) return;
        m.lines_per_notch = w.lines;
        m.chars_per_notch = w.chars;
        self.publish(m);
    }

    /// For a child of a foreign window: reads and handles what the server sent, without blocking. Returns false once the
    /// connection is lost or the window destroyed. A child of a `HostWindow` is pumped by the host: this does nothing and
    /// returns true.
    pub fn pump(self: *ChildWindow) bool {
        if (!self.owns_conn) return true;
        self.conn.poll() catch {
            self.closed = true;
        };
        while (self.conn.nextEvent()) |ev| self.dispatch(ev);
        self.imeTick();
        self.conn.flush() catch {
            self.closed = true;
        };
        if (self.surface_conn) |*b| b.drain();
        return !self.closed;
    }

    /// For a child of a foreign window: the socket to `poll` for readability before calling `pump`.
    pub fn fd(self: *const ChildWindow) std.posix.fd_t {
        return self.conn.fd;
    }

    /// For a child of a foreign window: the socket of the input method daemon, to `poll` besides `fd` and to call `pump` on
    /// when readable; -1 while there is none. It changes as a daemon connects or is dropped, so ask again after each `pump`.
    pub fn imeFd(self: *const ChildWindow) std.posix.fd_t {
        return self.ime.fd();
    }

    /// For a child of a foreign window: how many milliseconds the host may block in `poll` (on `fd` and `imeFd`) before it must
    /// call `pump`: the time left until the input method daemon is due to have answered the oldest key, whose text `pump` then
    /// types without it. Null when no key waits. Ask again after each `pump`.
    pub fn imeTimeoutMs(self: *const ChildWindow) ?u32 {
        return self.ime.timeoutMs();
    }

    /// Turns the typing of `text` events on or off, and says where the caret is, in physical pixels from the window's origin
    /// (the IME's candidate window goes there). Safe from any thread. The gate is effective at once: the next key press on the
    /// window thread sees it. The IME part (connecting to the daemon, its focus and the caret rectangle in root coordinates) is
    /// applied by the window thread, which a `HostWindow` child wakes, when it next pumps. Does nothing without
    /// `ChildOptions.keyboard`.
    pub fn setTextInput(self: *ChildWindow, enabled: bool, caret: input.Rect) void {
        if (!self.keyboard) return;
        self.caret_lock.lock();
        self.caret = caret;
        self.caret_gen +%= 1;
        self.caret_lock.unlock();
        self.text_on.store(enabled, .release);
        if (self.host) |h| h.wake();
    }

    /// Ends the input method's composition in progress without committing it: the daemon is told to reset it (`Reset`), what
    /// it then commits or composes for that composition is dropped, and a `preedit` showing is cleared with an empty one (a
    /// `preedit` queued before stays ahead of it). Text input stays on, the daemon focused and the caret where it was. For a
    /// consumer whose own focus moves to another field: the text would land in the wrong one. Safe from any thread; calls are
    /// counted, never merged with `setTextInput`, and the window thread applies them (once, however many) when it next pumps,
    /// which a `HostWindow` child wakes. Does nothing without `ChildOptions.keyboard`, with text input off, without the focus,
    /// or without a daemon.
    pub fn cancelComposition(self: *ChildWindow) void {
        if (!self.keyboard) return;
        _ = self.cancel_gen.fetchAdd(1, .acq_rel);
        if (self.host) |h| h.wake();
    }

    /// What the window wants of the IME now.
    fn imeWant(self: *ChildWindow) ime_mod.Want {
        self.caret_lock.lock();
        defer self.caret_lock.unlock();
        const on = self.text_on.load(.acquire);
        return .{ .focus = on and self.has_focus, .text_on = on, .cancel_gen = self.cancel_gen.load(.acquire), .caret_gen = self.caret_gen, .caret = self.caret };
    }

    /// What the IME hands back: the window thread's side of `ime.Ime`.
    const ImeCtx = struct {
        w: *ChildWindow,

        /// A committed codepoint.
        pub fn imeText(self: ImeCtx, cp: u21) void {
            if (self.w.text_on.load(.acquire)) self.w.pushText(cp);
        }

        /// The composition changed; a clearing one is delivered whatever the gate says.
        pub fn imePreedit(self: ImeCtx, p: input.Preedit) void {
            if (p.isEmpty() or self.w.text_on.load(.acquire)) _ = self.w.input.push(.{ .preedit = p });
        }

        /// A key the daemon left alone: type it through the keymap.
        pub fn imeKeyText(self: ImeCtx, keycode: u8, state: u16) void {
            if (!self.w.text_on.load(.acquire)) return;
            const xkb = &(self.w.xkb orelse return);
            self.w.typeText(xkb, keycode, state);
        }

        /// The window's origin in root coordinates.
        pub fn imeOrigin(self: ImeCtx) ?[2]i32 {
            const t = (self.w.conn.translate(self.w.window, self.w.conn.setup.root, 0, 0) catch return null) orelse return null;
            return .{ t.x, t.y };
        }
    };

    fn syncIme(self: *ChildWindow) void {
        if (self.xkb == null) return;
        self.ime.sync(ImeCtx{ .w = self }, self.imeWant());
    }

    /// Brings the IME up to date with the window's state and reads what the daemon said. Window thread.
    fn imeTick(self: *ChildWindow) void {
        if (self.xkb == null) return;
        self.syncIme();
        self.ime.service(ImeCtx{ .w = self });
    }

    /// Gives the window the keyboard focus; does nothing without `ChildOptions.keyboard`. For a pointer going down on the window.
    /// Window thread only.
    pub fn takeFocus(self: *ChildWindow) void {
        if (self.xkb == null) return;
        self.conn.setInputFocus(self.window, 2) catch {};
        self.conn.flush() catch {};
    }

    /// `KeyEvent.char`: the character the key types under `state` with Control and Alt cleared (as Win32 and the DOM do, so Ctrl+C
    /// is `c`), one scalar; 0 for a key that types nothing, a dead key, or a control character.
    fn charOf(xkb: *const x11_xkb.Xkb, keycode: u8, state: u16) u21 {
        const sym = xkb.symbol(keycode, state & ~@as(u16, x11_xkb.mod.control | x11_xkb.mod.mod1));
        if (keysym.isDead(sym)) return 0;
        const cp = keysym.toCodepoint(sym);
        return if (input.isTextCodepoint(cp)) cp else 0;
    }

    fn onKey(self: *ChildWindow, k: anytype) void {
        const xkb = &(self.xkb orelse return);
        const r = xkb.keyEvent(k.keycode, k.press, k.state);
        const ev: input.KeyEvent = .{
            .key = input.keyFromEvdev(k.keycode -| 8),
            .phase = if (k.press) .down else .up,
            .repeat = r.repeat,
            .mods = r.mods,
            .time_ms = k.time,
            .char = charOf(xkb, k.keycode, k.state),
        };
        self.key_time = k.time;
        self.last_state = k.state;
        self.held.track(ev);
        _ = self.input.push(.{ .key = ev });
        const text_on = self.text_on.load(.acquire);
        if (text_on) {
            // The daemon sees the key first; what it leaves alone types through the keymap, in key order, when it has answered.
            self.syncIme();
            if (self.ime.offerKey(ImeCtx{ .w = self }, xkb.symbol(k.keycode, k.state), k.keycode, k.state, k.press, k.time)) return;
        }
        if (!k.press) return;
        if (text_on) self.typeText(xkb, k.keycode, k.state) else self.compose_state = .{};
    }

    /// The `text` a key press types: the Compose result when it completes a sequence, nothing while one is in progress, else the
    /// keysym's own character (a dead key types nothing). Control, Alt and Super down type nothing.
    fn typeText(self: *ChildWindow, xkb: *const x11_xkb.Xkb, keycode: u8, state: u16) void {
        if (state & (x11_xkb.mod.control | x11_xkb.mod.mod1 | x11_xkb.mod.mod4) != 0) return;
        const sym = xkb.symbol(keycode, state);
        if (self.composeTable()) |t| switch (t.feed(&self.compose_state, sym)) {
            .composing, .cancelled => return,
            .composed => {
                for (t.result(self.compose_state)) |cp| self.pushText(cp);
                return;
            },
            .nothing => {},
        };
        if (!keysym.isDead(sym)) self.pushText(keysym.toCodepoint(sym));
    }

    fn pushText(self: *ChildWindow, cp: u21) void {
        if (input.isTextCodepoint(cp)) _ = self.input.push(.{ .text = cp });
    }

    /// The Compose table, read on first use; null when no Compose file exists.
    fn composeTable(self: *ChildWindow) ?*const compose.Table {
        if (!self.compose_tried) {
            self.compose_tried = true;
            self.compose = loadCompose(self.alloc) catch null;
        }
        return if (self.compose) |*t| t else null;
    }

    /// Keys held while focus leaves would never see their release: report it now, with the modifiers as each release leaves them.
    fn releaseHeld(self: *ChildWindow) void {
        const xkb = &(self.xkb orelse return);
        while (self.held.drain()) |k| {
            const keycode: u8 = @intCast(input.evdevFromKey(k).? + 8);
            const r = xkb.keyEvent(keycode, false, xkb.bits);
            const state = (self.last_state & 0xff00) | xkb.bits;
            _ = self.input.push(.{ .key = .{ .key = k, .phase = .up, .mods = r.mods, .time_ms = self.key_time, .char = charOf(xkb, keycode, state) } });
        }
        xkb.releaseAll();
        self.compose_state = .{};
    }

    /// Focus left the window (`FocusOut`) or arrived (`FocusIn`). A change a grab causes (a window manager's key grab: `mode` 1 and
    /// 2) releases the keys but is no `focus` event, so dragging the window does not flicker focus. `detail` 0 and 3 are the ones
    /// for this window itself; the others say focus is on a related window. Losing focus tells the IME first, so a composition
    /// showing is cleared (and, on a preedit window, committed as `text`) before the key releases and the `focus` event, as on
    /// Win32.
    fn onFocus(self: *ChildWindow, f: anytype) void {
        if (self.xkb == null or (f.detail != 0 and f.detail != 3)) return;
        const grab = f.mode == 1 or f.mode == 2;
        if (!f.focus_in and !grab) {
            self.has_focus = false;
            self.syncIme();
        }
        if (!f.focus_in) self.releaseHeld();
        if (grab) return;
        self.has_focus = f.focus_in;
        _ = self.input.push(.{ .focus = f.focus_in });
        if (f.focus_in) self.syncIme();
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

    /// Whether the window is out of sight: it or its host is unmapped. Window thread.
    fn hidden(self: *const ChildWindow) bool {
        return self.self_unmapped or self.host_unmapped;
    }

    /// Publishes the metrics for a change of `hidden` (the old value is `was`): 0 x 0 on hiding, the last size on showing.
    fn visibilityChanged(self: *ChildWindow, was: bool) void {
        const now = self.hidden();
        if (now == was) return;
        var m = self.metrics();
        m.width = if (now) 0 else self.size_w;
        m.height = if (now) 0 else self.size_h;
        if (!now) m.refresh_ns = self.displayRefresh(); // it may have been moved while out of sight
        self.publish(m);
    }

    /// The refresh interval of the display under the window's centre, 0 when unknown. Keeps the last value when the server cannot
    /// be asked. Window thread.
    fn displayRefresh(self: *ChildWindow) u32 {
        const r = &(self.randr orelse return 0);
        const pos = self.conn.rootPosition(self.window) catch return self.refresh_ns_.load(.acquire);
        return r.refreshAt(@as(i32, pos.x) + @as(i32, @intCast(self.size_w / 2)), @as(i32, pos.y) + @as(i32, @intCast(self.size_h / 2)));
    }

    /// The window, or the host it is in, may be on another display now (or the displays changed): publishes the new refresh interval
    /// if it differs.
    fn followDisplay(self: *ChildWindow) void {
        if (self.randr == null) return;
        var m = self.metrics();
        const now = self.displayRefresh();
        if (now == m.refresh_ns) return;
        m.refresh_ns = now;
        self.publish(m);
    }

    /// This window was unmapped or mapped.
    fn setSelfUnmapped(self: *ChildWindow, unmapped: bool) void {
        const was = self.hidden();
        self.self_unmapped = unmapped;
        self.visibilityChanged(was);
    }

    /// The host was unmapped or mapped.
    fn setHostUnmapped(self: *ChildWindow, unmapped: bool) void {
        const was = self.hidden();
        self.host_unmapped = unmapped;
        self.visibilityChanged(was);
    }

    /// Handles an event of the connection that is this child's: its size, its damage, the root's `Xft.dpi`.
    fn dispatch(self: *ChildWindow, ev: x11.Event) void {
        if (ev == .configure) self.ime.moved();
        const cur = self.metrics();
        switch (ev) {
            .configure => |c| if (c.window == self.window) {
                const moved = c.x != self.pos_x or c.y != self.pos_y or c.width != self.size_w or c.height != self.size_h;
                self.pos_x = c.x;
                self.pos_y = c.y;
                self.size_w = c.width;
                self.size_h = c.height;
                var m = cur;
                if (!self.hidden()) {
                    m.width = c.width;
                    m.height = c.height;
                }
                if (moved) m.refresh_ns = self.displayRefresh();
                if (!std.meta.eql(m, cur)) self.publish(m);
            },
            .unmap => |u| if (u.window == self.window) self.setSelfUnmapped(true),
            .map => |u| if (u.window == self.window) self.setSelfUnmapped(false),
            .expose => |e| if (e.window == self.window and e.count == 0) {
                if (self.damage_hook) |h| h(self.damage_ctx);
            },
            .property => |p| if (p.window == self.conn.setup.root and p.atom == x11.atom.RESOURCE_MANAGER) {
                const scale = readScale(self.conn) catch return;
                if (scale != cur.scale) {
                    var m = cur;
                    m.scale = scale;
                    self.publish(m);
                }
            },
            .destroy => |d| if (d.window == self.window) {
                self.closed = true;
            },
            .key => |k| if (k.window == self.window) self.onKey(k),
            .focus => |f| if (f.window == self.window) self.onFocus(f),
            .extension => |e| {
                if (self.xkb) |*x| if (x.isKeyboardChange(e.code, e.kind)) {
                    x.refresh(self.conn) catch {};
                    self.compose_state = .{}; // the keysyms of a sequence in progress may not be the keyboard's now
                };
                if (self.randr) |*r| if (r.isChange(e.code)) {
                    r.refresh(self.conn) catch {};
                    self.followDisplay();
                };
            },
            .generic => |g| if (g.extension == self.xi.opcode) {
                const presses = (g.evtype == xi2.evtype.button_press or g.evtype == xi2.evtype.touch_begin) and
                    g.bytes.len >= 28 and std.mem.readInt(u32, g.bytes[24..28], .little) == self.window;
                if (presses) self.takeFocus(); // as Win32's child does on a pointer going down
                if (self.xi.feed(g.bytes, &self.input) == .devices_changed) self.xi.refreshDevices(self.conn) catch {};
            },
            else => {},
        }
    }
};

/// Reads a file for `compose.zig`: null when it cannot be read.
fn readComposeFile(_: ?*anyopaque, alloc: std.mem.Allocator, path: []const u8) ?[]u8 {
    return (x11.readFile(alloc, path) catch return null) orelse return null;
}

/// An environment variable's value, null when unset or empty.
fn getenv(name: [*:0]const u8) ?[]const u8 {
    const v = std.mem.span(std.c.getenv(name) orelse return null);
    return if (v.len == 0) null else v;
}

/// The Compose table for the process's locale: `XCOMPOSEFILE`, `~/.XCompose`, then the locale's system file.
fn loadCompose(alloc: std.mem.Allocator) std.mem.Allocator.Error!?compose.Table {
    const env: compose.Env = .{
        .xcomposefile = getenv("XCOMPOSEFILE"),
        .home = getenv("HOME"),
        .lc_all = getenv("LC_ALL"),
        .lc_ctype = getenv("LC_CTYPE"),
        .lang = getenv("LANG"),
    };
    return compose.load(alloc, env, .{ .read = readComposeFile });
}

fn clampI16(v: i32) i16 {
    return @intCast(std.math.clamp(v, std.math.minInt(i16), std.math.maxInt(i16)));
}

fn clampU16(v: u32) u16 {
    return @intCast(@min(@max(v, 1), std.math.maxInt(u16)));
}

/// The atoms a top-level window's protocol uses.
const Atoms = struct {
    wm_protocols: u32,
    wm_delete_window: u32,
    net_wm_ping: u32,
    net_wm_name: u32,
    utf8_string: u32,
    net_wm_pid: u32,

    fn intern(conn: *x11.Conn) x11.Error!Atoms {
        var a: [6]u32 = undefined;
        try conn.internAtoms(&.{ "WM_PROTOCOLS", "WM_DELETE_WINDOW", "_NET_WM_PING", "_NET_WM_NAME", "UTF8_STRING", "_NET_WM_PID" }, &a);
        return .{ .wm_protocols = a[0], .wm_delete_window = a[1], .net_wm_ping = a[2], .net_wm_name = a[3], .utf8_string = a[4], .net_wm_pid = a[5] };
    }
};

/// A minimal top-level window that hosts one `ChildWindow` filling its client area. Useful for demos, tests and standalone
/// use; real hosts (Uno) provide their own parent (`Parent.x11`).
pub const HostWindow = struct {
    alloc: std.mem.Allocator,
    conn: x11.Conn,
    /// The X window id.
    window: u32,
    atoms: Atoms,
    child: ?*ChildWindow = null,
    /// The window was destroyed (`close`, or by someone else) or the connection was lost.
    closed: bool = false,
    /// The window manager asked it to close and `takeCloseRequest` has not yet reported that.
    close_requested: bool = false,
    /// The client size in physical pixels.
    width: u32,
    height: u32,
    /// The input focus is on this window or inside it.
    focused: bool = false,
    /// The window was unmapped (iconified) and not mapped since; a window never mapped is not.
    unmapped: bool = false,
    /// Where the window was last seen, in its parent's coordinates, to tell a move.
    x: i16 = 0,
    y: i16 = 0,
    /// Written by `wake`, polled by `wait`.
    wake_fd: i32,
    /// `DISPLAY` as it was when the window was made (a copy), for the children's own connections.
    display: ?[:0]u8 = null,

    /// Creates a top-level window with a client area of `width` x `height` physical pixels, on `DISPLAY`. `backend` `.auto`
    /// and `.x11` use X11.
    pub fn create(alloc: std.mem.Allocator, title: []const u8, width: u32, height: u32, visible: bool, backend: Backend) (Error || std.mem.Allocator.Error)!*HostWindow {
        if (backend == .wayland) return error.NoDisplay;
        const self = try alloc.create(HostWindow);
        errdefer alloc.destroy(self);
        var display: ?[:0]u8 = null;
        if (std.c.getenv("DISPLAY")) |d| if (d[0] != 0) {
            display = try alloc.dupeSentinel(u8, std.mem.span(d), 0);
        };
        errdefer if (display) |d| alloc.free(d);
        const efd = linux.eventfd(0, linux.EFD.CLOEXEC | linux.EFD.NONBLOCK);
        if (linux.errno(efd) != .SUCCESS) return error.CreateWindowFailed;
        errdefer _ = linux.close(@intCast(efd));
        // Whole, so every field without a value here takes its default; the connection lives in it from the start.
        self.* = .{
            .alloc = alloc,
            .conn = x11.Conn.connect(alloc, .{}) catch |e| return mapConnectError(e),
            .window = undefined,
            .atoms = undefined,
            .width = width,
            .height = height,
            .wake_fd = @intCast(efd),
            .display = display,
        };
        errdefer self.conn.deinit();
        const conn = &self.conn;
        self.atoms = Atoms.intern(conn) catch |e| return creationFailed(e);
        self.window = conn.allocId() catch |e| return creationFailed(e);
        self.open(title, visible) catch |e| return creationFailed(e);
        return self;
    }

    /// Makes the window, sets what a window manager reads, maps it if `visible` and waits for the server.
    fn open(self: *HostWindow, title: []const u8, visible: bool) x11.Error!void {
        const conn = &self.conn;
        try conn.createWindow(.{
            .id = self.window,
            .parent = conn.setup.root,
            .width = clampU16(self.width),
            .height = clampU16(self.height),
            .attrs = .{ .background_pixel = 0, .event_mask = x11.mask.structure_notify | x11.mask.focus_change },
        });
        try self.setProtocolProperties();
        try self.writeTitle(title);
        if (visible) try conn.mapWindow(self.window);
        try conn.sync();
    }

    /// The window manager hints: class, process, machine, and the protocols it may use to close or ping the window.
    fn setProtocolProperties(self: *HostWindow) x11.Error!void {
        const conn = &self.conn;
        const a = self.atoms;
        try conn.changeProperty(self.window, x11.atom.WM_CLASS, x11.atom.STRING, 8, .replace, "wgz\x00Wgz\x00");
        const protocols = [_]u32{ a.wm_delete_window, a.net_wm_ping };
        try conn.changeProperty(self.window, a.wm_protocols, x11.atom.ATOM, 32, .replace, std.mem.sliceAsBytes(&protocols));
        const pid: u32 = @intCast(linux.getpid());
        try conn.changeProperty(self.window, a.net_wm_pid, x11.atom.CARDINAL, 32, .replace, std.mem.asBytes(&pid));
        var host_buf: [64]u8 = undefined;
        try conn.changeProperty(self.window, x11.atom.WM_CLIENT_MACHINE, x11.atom.STRING, 8, .replace, x11.hostName(&host_buf));
    }

    /// Destroys the window and frees this object. Destroy the child first.
    pub fn destroy(self: *HostWindow) void {
        if (!self.closed) {
            self.conn.destroyWindow(self.window) catch {};
            self.conn.flush() catch {};
        }
        self.conn.deinit();
        _ = linux.close(self.wake_fd);
        if (self.display) |d| self.alloc.free(d);
        self.alloc.destroy(self);
    }

    /// Sets the window's title (UTF-8; as much as fits in one request).
    pub fn setTitle(self: *HostWindow, title: []const u8) void {
        self.writeTitle(title) catch {};
        self.conn.flush() catch {};
    }

    fn writeTitle(self: *HostWindow, title: []const u8) x11.Error!void {
        var n = @min(title.len, 4096);
        while (n > 0 and n < title.len and title[n] & 0xC0 == 0x80) n -= 1; // not in the middle of a codepoint
        const t = title[0..n];
        try self.conn.changeProperty(self.window, self.atoms.net_wm_name, self.atoms.utf8_string, 8, .replace, t);
        try self.conn.changeProperty(self.window, x11.atom.WM_NAME, self.atoms.utf8_string, 8, .replace, t);
    }

    /// Keeps `child` sized to this window's client area from now on.
    pub fn attach(self: *HostWindow, child: *ChildWindow) void {
        self.child = child;
        child.setBounds(0, 0, self.width, self.height);
        self.settle();
    }

    /// Resizes the window so its client area is `width` x `height` physical pixels. The child follows, and has published its
    /// new size, when this returns (unless a window manager disagrees; its answer arrives with `pump`).
    pub fn resizeClient(self: *HostWindow, width: u32, height: u32) void {
        self.conn.configureWindow(self.window, .{ .width = @max(width, 1), .height = @max(height, 1) }) catch {};
        self.settle();
    }

    /// Runs round trips until the server's answers to what was just sent, and the requests they cause, have been handled.
    fn settle(self: *HostWindow) void {
        for (0..4) |_| {
            self.conn.sync() catch |e| switch (e) {
                error.RequestFailed => {},
                else => {
                    self.closed = true;
                    return;
                },
            };
            if (self.dispatchAll() == 0) return;
        }
    }

    /// Handles the queued events; returns how many there were.
    fn dispatchAll(self: *HostWindow) usize {
        var n: usize = 0;
        while (self.conn.nextEvent()) |ev| : (n += 1) self.handle(ev);
        return n;
    }

    fn handle(self: *HostWindow, ev: x11.Event) void {
        switch (ev) {
            .client_message => |m| if (m.window == self.window and m.type == self.atoms.wm_protocols) {
                const protocol = std.mem.readInt(u32, m.data[0..4], .little);
                if (protocol == self.atoms.wm_delete_window) {
                    self.close_requested = true;
                    if (self.child) |ch| _ = ch.input.push(.close_request);
                } else if (protocol == self.atoms.net_wm_ping) {
                    // The window manager's liveness check: send the message back to the root window.
                    var words: [5]u32 = undefined;
                    for (&words, 0..) |*w, i| w.* = std.mem.readInt(u32, m.data[i * 4 ..][0..4], .little);
                    const reply = x11.clientMessageEvent(self.conn.setup.root, m.type, words);
                    self.conn.sendEvent(self.conn.setup.root, false, x11.mask.substructure_notify | x11.mask.substructure_redirect, &reply) catch {};
                }
            },
            .focus => |f| if (f.window == self.window) self.onFocus(f) else self.forward(ev),
            .destroy => |d| if (d.window == self.window) {
                self.closed = true;
            } else self.forward(ev),
            .unmap => |u| if (u.window == self.window) self.setUnmapped(true) else self.forward(ev),
            .map => |u| if (u.window == self.window) self.setUnmapped(false) else self.forward(ev),
            .configure => |c| if (c.window == self.window) {
                self.width = c.width;
                self.height = c.height;
                if (self.child) |ch| {
                    ch.setBounds(0, 0, c.width, c.height);
                    ch.ime.moved();
                }
                if (c.x != self.x or c.y != self.y) {
                    self.x = c.x;
                    self.y = c.y;
                    if (self.child) |ch| ch.followDisplay(); // the child has not moved in the host: it does not hear of this
                }
            } else self.forward(ev),
            else => self.forward(ev),
        }
    }

    fn setUnmapped(self: *HostWindow, unmapped: bool) void {
        self.unmapped = unmapped;
        if (self.child) |ch| ch.setHostUnmapped(unmapped);
    }

    /// Keeps `focused`, and hands the keyboard focus to a keyboard child when it lands on the host itself (as Win32's host forwards
    /// `WM_SETFOCUS`). `detail` 0, 2 and 3 of a `FocusIn` are focus arriving at this window, 1 and 4 inside it; of a `FocusOut`, 2 is
    /// focus moving to a window inside (still `focused`) and the others focus leaving. 5 to 7 are the pointer's and ignored.
    fn onFocus(self: *HostWindow, f: anytype) void {
        if (f.detail > 4) return;
        if (f.focus_in) {
            self.focused = true;
            if (f.detail == 0 or f.detail == 2 or f.detail == 3) if (self.child) |ch| ch.takeFocus();
        } else if (f.detail != 2) {
            self.focused = false;
        }
    }

    fn forward(self: *HostWindow, ev: x11.Event) void {
        if (self.child) |ch| ch.dispatch(ev);
    }

    /// Reports, once, that the window manager asked the window to close (`WM_DELETE_WINDOW`: the close button, Alt+F4), and
    /// clears it; requests that arrive before it is called are one. The window is untouched: the host ignores the request
    /// (and goes on) or accepts it with `close`. Window thread, after `pump`.
    pub fn takeCloseRequest(self: *HostWindow) bool {
        const r = self.close_requested;
        self.close_requested = false;
        return r;
    }

    /// Destroys the window on the server, so `pump` returns false from now on; the object lives until `destroy` (destroy the
    /// child first, as always). How a host accepts a close request. Does nothing once closed. Window thread.
    pub fn close(self: *HostWindow) void {
        if (self.closed) return;
        self.closed = true;
        self.conn.destroyWindow(self.window) catch {};
        self.conn.flush() catch {};
    }

    /// Handles pending events without blocking; returns false once the window has been destroyed (`close`, someone else, or
    /// because the connection to the server was lost). A close request does not make it false: see `takeCloseRequest`.
    pub fn pump(self: *HostWindow) bool {
        self.conn.poll() catch {
            self.closed = true;
        };
        _ = self.dispatchAll();
        if (self.child) |ch| ch.imeTick();
        self.conn.flush() catch {
            self.closed = true;
        };
        if (self.child) |ch| if (ch.surface_conn) |*b| b.drain();
        return !self.closed;
    }

    /// Blocks until there is something for `pump` to handle, `wake` is called, or `timeout_ms` has passed, whichever is
    /// first (`std.math.maxInt(u32)` has no timeout). It may also return early, so loop on the condition being waited for.
    pub fn wait(self: *HostWindow, timeout_ms: u32) void {
        if (self.conn.hasEvents()) return;
        self.conn.flush() catch {};
        var pfds = [_]linux.pollfd{
            .{ .fd = self.conn.fd, .events = linux.POLL.IN },
            .{ .fd = self.wake_fd, .events = linux.POLL.IN },
            .{ .fd = if (self.child) |ch| ch.ime.fd() else -1, .events = linux.POLL.IN }, // a negative fd is ignored
        };
        var limit = timeout_ms; // a key the daemon owes an answer for is dropped when its time is up
        if (self.child) |ch| if (ch.ime.timeoutMs()) |t| {
            limit = @min(limit, t);
        };
        _ = linux.poll(&pfds, pfds.len, if (limit == std.math.maxInt(u32)) -1 else @intCast(@min(limit, std.math.maxInt(i32))));
        if (pfds[1].revents & linux.POLL.IN != 0) {
            var count: u64 = undefined;
            _ = linux.read(self.wake_fd, std.mem.asBytes(&count), @sizeOf(u64));
        }
    }

    /// Ends a `wait` (a later one if none is in progress). Safe from any thread.
    pub fn wake(self: *HostWindow) void {
        const one: u64 = 1;
        _ = linux.write(self.wake_fd, std.mem.asBytes(&one), @sizeOf(u64));
    }
};
