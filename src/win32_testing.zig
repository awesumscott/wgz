//! Win32 test support, exported as `wgz.win32.testing`: `FakeIme`, an IME in the process for driving a `ChildWindow`'s preedit
//! and text path end to end, the counterpart of `wgz.linux.testing.ime` (see `docs/design/input.md`, A fake IME on Windows).
//!
//! It sits on both sides of the window: it sends the window the messages an IME sends (`WM_IME_STARTCOMPOSITION`,
//! `WM_IME_COMPOSITION`, `WM_IME_ENDCOMPOSITION`, and a result's `WM_CHAR`s), and it answers the IMM calls the window makes, by
//! installing its own `Imm` table as `ChildWindow.imm`. Not covered: imm32 and TSF themselves, a real IME's message order,
//! and where the candidate window lands on screen.
const std = @import("std");
const win32 = @import("surface_win32.zig");
const input = @import("wgz_input");

extern "user32" fn SendMessageW(win32.HWND, u32, win32.WPARAM, win32.LPARAM) callconv(.winapi) win32.LRESULT;
extern "user32" fn PostMessageW(win32.HWND, u32, win32.WPARAM, win32.LPARAM) callconv(.winapi) i32;

const comp_flags: win32.LPARAM = input.gcs.compstr | input.gcs.cursorpos | input.gcs.compattr;

/// A scripted IME for one `ChildWindow`. Keep it at one address while attached (the window holds a pointer to it). `attach`
/// and `detach` belong to the window thread; `compose`, `commit` and `cancel` may be called from any thread, since the
/// messages go by `SendMessageW` and return once the window thread has handled them (it must be pumping); the read-backs
/// are for the test thread once the window thread is idle.
pub const FakeIme = struct {
    /// How a result string's `WM_CHAR`s reach the window: the two ways `DefWindowProc` may deliver them.
    pub const ResultMode = enum {
        /// Sent from inside `defProc` while the window handles `WM_IME_COMPOSITION`.
        sent,
        /// Posted from inside `defProc`, so they wait in the queue, ahead of anything the window posts after passing the message
        /// on.
        posted,
    };

    /// How `attach` sets the fake up.
    pub const Options = struct {
        result: ResultMode = .sent,
        /// The window's `CPS_CANCEL` commits the composition (a result string, then `WM_IME_ENDCOMPOSITION`) instead of
        /// dropping it: `ImmNotifyIME` documents no result for it, but an IME may make one, as an ibus engine commits on
        /// `Reset` (`wgz.linux.testing.ime`'s `reset_commits`).
        cancel_commits: bool = false,
    };

    /// UTF-16 units the fake holds for a composition or a result: more than the window reads, so a long one is clipped by
    /// the window and not here.
    pub const max_units = 2 * win32.Composition.max_units;

    child: ?*win32.ChildWindow = null,
    table: win32.Imm = undefined,
    mode: ResultMode = .sent,
    cancel_commits: bool = false,
    attached_: std.atomic.Value(bool) = .init(false),
    open: std.atomic.Value(bool) = .init(false),
    cancels_: std.atomic.Value(u32) = .init(0),
    results_: std.atomic.Value(u32) = .init(0),
    chars_: std.atomic.Value(u32) = .init(0),
    shown: bool = false,
    comp_form: ?win32.COMPOSITIONFORM = null,
    cand_form: ?win32.CANDIDATEFORM = null,
    comp: [max_units]u16 = undefined,
    comp_len: usize = 0,
    attrs: [max_units]u8 = undefined,
    cursor: u16 = 0,
    result: [max_units]u16 = undefined,
    result_len: usize = 0,

    /// Installs the fake as `child`'s IME. It starts attached when the window's IME is (text input on). Window thread.
    pub fn attach(self: *FakeIme, child: *win32.ChildWindow, opts: Options) void {
        self.* = .{ .child = child, .mode = opts.result, .cancel_commits = opts.cancel_commits };
        self.attached_.store(child.ime_on, .release);
        self.table = .{
            .ctx = self,
            .getContext = getContext,
            .releaseContext = releaseContext,
            .associateContext = associateContext,
            .associateContextEx = associateContextEx,
            .setCompositionWindow = setCompositionWindow,
            .setCandidateWindow = setCandidateWindow,
            .getCompositionString = getCompositionString,
            .notify = notify,
            .defProc = defProc,
        };
        child.imm = &self.table;
    }

    /// Gives the window the system's IME back. Window thread.
    pub fn detach(self: *FakeIme) void {
        if (self.child) |c| c.imm = &win32.Imm.system;
        self.child = null;
    }

    /// Composes `text` (UTF-8) with the caret at byte offset `cursor` and, when `target` is given, that byte range as the
    /// clause being converted (`ATTR_TARGET_CONVERTED`). Sends `WM_IME_STARTCOMPOSITION` when no composition is open, then
    /// `WM_IME_COMPOSITION` with `GCS_COMPSTR | GCS_COMPATTR | GCS_CURSORPOS`. False, and nothing sent, while the window has
    /// detached its context (text input off).
    pub fn compose(self: *FakeIme, text: []const u8, cursor: usize, target: ?input.PreeditRange) bool {
        if (!self.attached()) return false;
        self.setComposition(text, cursor, target);
        self.start();
        self.send(input.wm.ime_composition, 0, comp_flags);
        return true;
    }

    /// Commits `text` (UTF-8): `WM_IME_COMPOSITION` with `GCS_RESULTSTR`, whose UTF-16 units reach the window as `WM_CHAR`s
    /// from `defProc`, the way `Options.result` says. With `next`, the composition goes on with that text (caret at its end) in the same
    /// message, the Korean shape; without, `WM_IME_ENDCOMPOSITION` follows. False, and nothing sent, while detached.
    pub fn commit(self: *FakeIme, text: []const u8, next: ?[]const u8) bool {
        if (!self.attached()) return false;
        self.result_len = toUtf16(&self.result, text);
        self.start();
        if (next) |n| self.setComposition(n, n.len, null) else self.comp_len = 0;
        var flags: win32.LPARAM = input.gcs.resultstr;
        if (next != null) flags |= comp_flags;
        self.sendResult(flags);
        if (next == null) self.end();
        return true;
    }

    /// The user's Escape: an empty `WM_IME_COMPOSITION`, then `WM_IME_ENDCOMPOSITION`. Nothing when no composition is open.
    pub fn cancel(self: *FakeIme) void {
        if (!self.open.load(.acquire)) return;
        self.comp_len = 0;
        self.cursor = 0;
        self.send(input.wm.ime_composition, 0, comp_flags);
        self.end();
    }

    /// Whether the window has the context attached (text input on).
    pub fn attached(self: *const FakeIme) bool {
        return self.attached_.load(.acquire);
    }

    /// Whether a composition is open: started and neither committed nor cancelled.
    pub fn composing(self: *const FakeIme) bool {
        return self.open.load(.acquire);
    }

    /// How many times the window cancelled the composition (`ImmNotifyIME` with `NI_COMPOSITIONSTR`, `CPS_CANCEL`).
    pub fn cancels(self: *const FakeIme) u32 {
        return self.cancels_.load(.acquire);
    }

    /// How many result strings the fake has sent (`WM_IME_COMPOSITION` with `GCS_RESULTSTR`), whether or not the window typed
    /// them.
    pub fn results(self: *const FakeIme) u32 {
        return self.results_.load(.acquire);
    }

    /// How many `WM_CHAR` units the fake has delivered for results.
    pub fn charsDelivered(self: *const FakeIme) u32 {
        return self.chars_.load(.acquire);
    }

    /// Where the window last placed the composition window, null before it did.
    pub fn compositionForm(self: *const FakeIme) ?win32.COMPOSITIONFORM {
        return self.comp_form;
    }

    /// Where the window last placed the candidate window, null before it did.
    pub fn candidateForm(self: *const FakeIme) ?win32.CANDIDATEFORM {
        return self.cand_form;
    }

    /// Whether the last `WM_IME_SETCONTEXT` that reached `DefWindowProc` asked for the IME's composition window
    /// (`ISC_SHOWUICOMPOSITIONWINDOW`). The test sends the message itself.
    pub fn compositionWindowShown(self: *const FakeIme) bool {
        return self.shown;
    }

    // ------------------------------------------------------------ the IME's side

    fn hwnd(self: *const FakeIme) win32.HWND {
        return self.child.?.hwnd;
    }

    fn send(self: *FakeIme, msg: u32, w: win32.WPARAM, l: win32.LPARAM) void {
        _ = SendMessageW(self.hwnd(), msg, w, l);
    }

    fn start(self: *FakeIme) void {
        if (self.open.swap(true, .acq_rel)) return;
        self.send(input.wm.ime_startcomposition, 0, 0);
    }

    /// Sends the result in `result` with `flags`, then forgets it.
    fn sendResult(self: *FakeIme, flags: win32.LPARAM) void {
        _ = self.results_.fetchAdd(1, .acq_rel);
        self.send(input.wm.ime_composition, 0, flags);
        self.result_len = 0;
    }

    fn end(self: *FakeIme) void {
        self.open.store(false, .release);
        self.comp_len = 0;
        self.send(input.wm.ime_endcomposition, 0, 0);
    }

    fn setComposition(self: *FakeIme, text: []const u8, cursor: usize, target: ?input.PreeditRange) void {
        self.comp_len = toUtf16(&self.comp, text);
        self.cursor = @intCast(unitsBefore(text, cursor));
        @memset(self.attrs[0..self.comp_len], 0);
        if (target) |t| {
            const a = unitsBefore(text, t.start);
            const b = unitsBefore(text, t.end);
            @memset(self.attrs[a..b], win32.ATTR_TARGET_CONVERTED);
        }
    }

    /// The result's units as `WM_CHAR`s, posted or sent.
    fn deliverResult(self: *FakeIme, post: bool) void {
        for (self.result[0..self.result_len]) |u| {
            if (post) _ = PostMessageW(self.hwnd(), input.wm.char, u, 1) else _ = SendMessageW(self.hwnd(), input.wm.char, u, 1);
            _ = self.chars_.fetchAdd(1, .acq_rel);
        }
    }

    fn toUtf16(out: []u16, text: []const u8) usize {
        return std.unicode.utf8ToUtf16Le(out, text[0..utf8Prefix(text, out.len)]) catch 0;
    }

    /// The longest prefix of `text` whose UTF-16 form fits in `units`.
    fn utf8Prefix(text: []const u8, units: usize) usize {
        var i: usize = 0;
        var n: usize = 0;
        while (i < text.len) {
            const w = std.unicode.utf8ByteSequenceLength(text[i]) catch return i;
            const u: usize = if (w == 4) 2 else 1;
            if (n + u > units) return i;
            n += u;
            i += w;
        }
        return i;
    }

    /// The UTF-16 units of `text` before byte offset `byte`.
    fn unitsBefore(text: []const u8, byte: usize) usize {
        var buf: [max_units]u16 = undefined;
        return toUtf16(&buf, text[0..@min(byte, text.len)]);
    }

    fn of(ctx: ?*anyopaque) *FakeIme {
        return @ptrCast(@alignCast(ctx.?));
    }

    fn getContext(ctx: ?*anyopaque, _: win32.HWND) ?win32.HIMC {
        const self = of(ctx);
        return if (self.attached()) @ptrCast(self) else null;
    }

    fn releaseContext(_: ?*anyopaque, _: win32.HWND, _: win32.HIMC) i32 {
        return 1;
    }

    fn associateContext(ctx: ?*anyopaque, _: win32.HWND, himc: ?win32.HIMC) ?win32.HIMC {
        const self = of(ctx);
        const was = self.attached_.swap(himc != null, .acq_rel);
        return if (was) @ptrCast(self) else null;
    }

    fn associateContextEx(ctx: ?*anyopaque, _: win32.HWND, _: ?win32.HIMC, _: u32) i32 {
        of(ctx).attached_.store(true, .release);
        return 1;
    }

    fn setCompositionWindow(ctx: ?*anyopaque, _: win32.HIMC, form: *const win32.COMPOSITIONFORM) i32 {
        of(ctx).comp_form = form.*;
        return 1;
    }

    fn setCandidateWindow(ctx: ?*anyopaque, _: win32.HIMC, form: *const win32.CANDIDATEFORM) i32 {
        of(ctx).cand_form = form.*;
        return 1;
    }

    fn copyOut(src: []const u8, buf: ?*anyopaque, len: u32) i32 {
        if (len == 0) return @intCast(src.len);
        const n = @min(src.len, len);
        @memcpy(@as([*]u8, @ptrCast(buf.?))[0..n], src[0..n]);
        return @intCast(n);
    }

    fn getCompositionString(ctx: ?*anyopaque, _: win32.HIMC, index: u32, buf: ?*anyopaque, len: u32) i32 {
        const self = of(ctx);
        return switch (index) {
            input.gcs.compstr => copyOut(std.mem.sliceAsBytes(self.comp[0..self.comp_len]), buf, len),
            input.gcs.compattr => copyOut(self.attrs[0..self.comp_len], buf, len),
            input.gcs.cursorpos => self.cursor,
            input.gcs.resultstr => copyOut(std.mem.sliceAsBytes(self.result[0..self.result_len]), buf, len),
            else => 0,
        };
    }

    fn notify(ctx: ?*anyopaque, _: win32.HIMC, action: u32, index: u32, _: u32) i32 {
        const self = of(ctx);
        if (action != win32.NI_COMPOSITIONSTR or index != win32.CPS_CANCEL) return 0;
        _ = self.cancels_.fetchAdd(1, .acq_rel);
        if (!self.cancel_commits or !self.open.load(.acquire)) {
            self.cancel();
            return 1;
        }
        @memcpy(self.result[0..self.comp_len], self.comp[0..self.comp_len]);
        self.result_len = self.comp_len;
        self.comp_len = 0;
        self.sendResult(input.gcs.resultstr);
        self.end();
        return 1;
    }

    fn defProc(ctx: ?*anyopaque, _: win32.HWND, msg: u32, _: win32.WPARAM, lparam: win32.LPARAM) win32.LRESULT {
        const self = of(ctx);
        switch (msg) {
            input.wm.ime_setcontext => self.shown = @as(usize, @bitCast(lparam)) & input.gcs.isc_showuicompositionwindow != 0,
            input.wm.ime_composition => if (lparam & input.gcs.resultstr != 0) self.deliverResult(self.mode == .posted),
            else => {},
        }
        return 0;
    }
};
