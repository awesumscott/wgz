//! Text input on Android (`docs/design/android.md`, W5) as a pure state machine. The host's Java view (`TextInput.java`) hands
//! over what the IME does to its `InputConnection` (compose, commit, finish, select), each call stamped with the generation of the
//! connection that made it; `Text` turns them into `text` and `preedit` events under the rules of `docs/design/input.md`: a
//! commit is preceded by an empty `preedit`, cancelling discards, and focus loss commits wgz's own copy of the composition.
//!
//! Main thread only: the activity's callbacks and the connection's calls both run there.
const std = @import("std");
const input = @import("wgz_input");
const keys = @import("keys.zig");

/// The most UTF-16 units of a composition wgz keeps its own copy of (committed on focus loss), as on Win32.
pub const max_units = 512;

/// The text input state of one activity.
pub const Text = struct {
    /// Text input is on (`setTextInput` as the main thread applied it): `text` is delivered, and the view has a connection.
    on: bool = false,
    /// The generation of the connection that may speak; a call from an older one is dropped.
    gen: u32 = 0,
    /// The composition, its own copy (at most `max_units` UTF-16 units), and whether a non-empty `preedit` of it was delivered
    /// and not cleared.
    units: [max_units]u16 = undefined,
    len: u16 = 0,
    showing: bool = false,
    /// The caret or selection inside the composition, in UTF-16 units.
    cursor: input.PreeditRange = .{ .start = 0, .end = 0 },

    /// The view made a new connection (`onCreateInputConnection`): only it may speak from now on. A composition still showing
    /// belongs to a session the IME has left, so it is discarded. Answers the connection's generation.
    pub fn connect(self: *Text, sink: anytype) u32 {
        self.clear(sink);
        self.gen +%= 1;
        return self.gen;
    }

    /// `setComposingText(units, new_cursor)`: the composition is now `units`, with the caret where `new_cursor` puts it (above 0,
    /// from the end of the text, less one; otherwise from its start; clamped to the text). Empty text clears it. wgz keeps the
    /// first `max_units` units, less one when the cut would split a surrogate pair.
    pub fn compose(self: *Text, gen: u32, units: []const u16, new_cursor: i32, sink: anytype) void {
        if (!self.speaks(gen)) return;
        var n: u16 = @intCast(@min(units.len, max_units));
        // A cut between the halves of a pair would leave a lone high surrogate, shown as U+FFFD and dropped from a commit.
        if (n < units.len and n > 0 and units[n - 1] >= 0xD800 and units[n - 1] <= 0xDBFF) n -= 1;
        @memcpy(self.units[0..n], units[0..n]);
        self.len = n;
        const len: i64 = @intCast(units.len);
        const at: i64 = if (new_cursor > 0) len + new_cursor - 1 else new_cursor;
        const caret: u16 = @intCast(std.math.clamp(at, 0, n));
        self.cursor = .{ .start = caret, .end = caret };
        self.show(sink);
    }

    /// `setSelection(start, end)` while composing: the selection inside the composition (clamped to it), as the preedit's cursor.
    /// Nothing without a composition (wgz keeps no text of the app's).
    pub fn select(self: *Text, gen: u32, start: i32, end: i32, sink: anytype) void {
        if (!self.speaks(gen) or self.len == 0) return;
        const a: u16 = @intCast(std.math.clamp(@min(start, end), 0, self.len));
        const b: u16 = @intCast(std.math.clamp(@max(start, end), 0, self.len));
        self.cursor = .{ .start = a, .end = b };
        self.show(sink);
    }

    /// `commitText(units)`: the composition, if any, is replaced by `units`, delivered as `text` after the empty `preedit`.
    pub fn commit(self: *Text, gen: u32, units: []const u16, sink: anytype) void {
        if (!self.speaks(gen)) return;
        self.clear(sink);
        deliver(units, sink);
    }

    /// `finishComposingText()`: the composition is kept as it is, delivered as `text` after the empty `preedit`.
    pub fn finish(self: *Text, gen: u32, sink: anytype) void {
        if (!self.speaks(gen)) return;
        self.commitOwn(sink);
    }

    /// `cancelComposition`, or text input going off: the composition ends uncommitted (an empty `preedit` if one shows) and the
    /// connection that made it is silenced. Answers whether there was one, so the IME must be restarted to forget it.
    pub fn cancel(self: *Text, sink: anytype) bool {
        if (self.len == 0 and !self.showing) return false;
        self.clear(sink);
        self.gen +%= 1;
        return true;
    }

    /// The window lost focus: the composition is committed from wgz's copy (the empty `preedit`, then its text) and the
    /// connection that made it is silenced, so the IME cannot commit it a second time. Answers whether there was one, so the IME
    /// must be restarted to forget it. The host then releases the keys and reports `focus == false`.
    pub fn focusLost(self: *Text, sink: anytype) bool {
        if (self.len == 0 and !self.showing) return false;
        self.commitOwn(sink);
        self.gen +%= 1;
        return true;
    }

    /// Text input turned on or off (applied on the main thread). Off cancels as `cancel` does; answers whether the IME must
    /// forget a composition.
    pub fn setOn(self: *Text, on: bool, sink: anytype) bool {
        self.on = on;
        return if (on) false else self.cancel(sink);
    }

    /// A key the IME left alone: its character as `text`, when text input is on, the key went down (or repeats), and neither
    /// Control, Meta nor the left Alt is held (those are shortcuts, as on Win32 and X11; the right Alt is AltGr).
    pub fn key(self: *const Text, r: keys.KeyRecord, sink: anytype) void {
        if (!self.on or r.char == 0 or r.action != @backingInt(keys.Action.down)) return;
        const m = keys.meta;
        if (r.meta & (m.ctrl_on | m.meta_on) != 0) return;
        if (r.meta & m.alt_on != 0 and r.meta & m.alt_right_on == 0) return;
        sink.push(.{ .text = r.char });
    }

    fn speaks(self: *const Text, gen: u32) bool {
        return self.on and gen == self.gen;
    }

    /// Delivers the composition as it is now: a `preedit` of it, or, empty, the clearing one if one shows.
    fn show(self: *Text, sink: anytype) void {
        if (self.len == 0) return self.clear(sink);
        sink.push(.{ .preedit = input.Preedit.fromUtf16(self.units[0..self.len], self.cursor) });
        self.showing = true;
    }

    /// Ends the composition: the empty `preedit` if one shows.
    fn clear(self: *Text, sink: anytype) void {
        self.len = 0;
        self.cursor = .{ .start = 0, .end = 0 };
        if (!self.showing) return;
        self.showing = false;
        sink.push(.{ .preedit = .{} });
    }

    /// Commits wgz's copy: the empty `preedit`, then the text.
    fn commitOwn(self: *Text, sink: anytype) void {
        var copy: [max_units]u16 = undefined;
        const n = self.len;
        @memcpy(copy[0..n], self.units[0..n]);
        self.clear(sink);
        deliver(copy[0..n], sink);
    }
};

/// `units` as `text` events, one per codepoint: surrogates paired, lone halves and what is not text dropped.
fn deliver(units: []const u16, sink: anytype) void {
    var pairs: input.Utf16Assembler = .{};
    for (units) |unit| {
        const cp = pairs.push(unit) orelse continue;
        if (input.isTextCodepoint(cp)) sink.push(.{ .text = cp });
    }
}

// ---------------------------------------------------------------- tests

const T = std.testing;

/// What `Text` delivered, as words: `text <hex>`, `preedit <hex.hex> <start>..<end>`, `preedit -` for the empty one.
const Recorder = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    fn push(r: *Recorder, ev: input.InputEvent) void {
        var w: std.Io.Writer = .fixed(r.buf[r.len..]);
        if (r.len != 0) w.writeByte(' ') catch unreachable;
        // `Text` delivers text and preedit events only: any other is the inactive field `ev.text` names, which panics.
        if (ev != .preedit) {
            w.print("text {x}", .{ev.text}) catch unreachable;
        } else if (ev.preedit.isEmpty()) {
            w.writeAll("preedit -") catch unreachable;
        } else {
            const p = ev.preedit;
            w.writeAll("preedit ") catch unreachable;
            const view = std.unicode.Utf8View.init(p.text()) catch unreachable;
            var it = view.iterator();
            var first = true;
            while (it.nextCodepoint()) |cp| : (first = false) w.print("{s}{x}", .{ if (first) "" else ".", cp }) catch unreachable;
            const c = p.cursor.?;
            w.print(" {d}..{d}", .{ c.start, c.end }) catch unreachable;
        }
        r.len += w.end;
    }

    fn take(r: *Recorder) []const u8 {
        defer r.len = 0;
        return r.buf[0..r.len];
    }
};

fn turnedOn(r: *Recorder) struct { Text, u32 } {
    var t: Text = .{};
    _ = t.setOn(true, r);
    const g = t.connect(r);
    return .{ t, g };
}

const u = std.unicode.utf8ToUtf16LeStringLiteral;

test "Korean: each syllable composes, and a commit follows an empty preedit" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u("ㅎ"), 1, &r);
    t.compose(g, u("하"), 1, &r);
    t.compose(g, u("한"), 1, &r);
    t.commit(g, u("한"), &r);
    // The caret after the syllable, in UTF-8 bytes.
    try T.expectEqualStrings("preedit 314e 3..3 preedit d558 3..3 preedit d55c 3..3 preedit - text d55c", r.take());
    t.commit(g, u("a"), &r);
    try T.expectEqualStrings("text 61", r.take());
}

test "finishComposingText keeps the composition as text; nothing composing, nothing" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u("ab"), 1, &r);
    t.finish(g, &r);
    try T.expectEqualStrings("preedit 61.62 2..2 preedit - text 61 text 62", r.take());
    t.finish(g, &r);
    try T.expectEqualStrings("", r.take());
}

test "the caret: past the end above 0, from the start otherwise, clamped; setSelection inside the composition" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u("abc"), 0, &r);
    t.compose(g, u("abc"), -2, &r);
    t.compose(g, u("abc"), 9, &r);
    t.select(g, 2, 1, &r);
    t.select(g, -1, 7, &r);
    try T.expectEqualStrings("preedit 61.62.63 0..0 preedit 61.62.63 0..0 preedit 61.62.63 3..3 preedit 61.62.63 1..2 preedit 61.62.63 0..3", r.take());
    // Without a composition setSelection is about the app's text, which wgz does not keep.
    t.compose(g, u(""), 1, &r);
    t.select(g, 0, 1, &r);
    try T.expectEqualStrings("preedit -", r.take());
}

test "an empty composition clears the one showing, and is nothing when none shows" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u(""), 1, &r);
    try T.expectEqualStrings("", r.take());
    t.compose(g, u("x"), 1, &r);
    t.compose(g, u(""), 1, &r);
    t.commit(g, u("y"), &r);
    try T.expectEqualStrings("preedit 78 1..1 preedit - text 79", r.take());
}

test "cancel discards: one empty preedit, no text, and the connection that composed is silenced" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    try T.expect(!t.cancel(&r));
    t.compose(g, u("가"), 1, &r);
    try T.expect(t.cancel(&r));
    try T.expectEqualStrings("preedit ac00 3..3 preedit -", r.take());
    t.commit(g, u("가"), &r);
    t.finish(g, &r);
    t.compose(g, u("나"), 1, &r);
    try T.expectEqualStrings("", r.take());
    try T.expect(t.on);
    const g2 = t.connect(&r);
    t.commit(g2, u("z"), &r);
    try T.expectEqualStrings("text 7a", r.take());
}

test "focus loss commits wgz's copy: the empty preedit, then the text; the old connection cannot commit it again" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    try T.expect(!t.focusLost(&r));
    t.compose(g, u("하"), 1, &r);
    t.compose(g, u("한"), 1, &r);
    _ = r.take();
    try T.expect(t.focusLost(&r));
    try T.expectEqualStrings("preedit - text d55c", r.take());
    t.commit(g, u("한"), &r);
    t.finish(g, &r);
    try T.expectEqualStrings("", r.take());
}

test "the copy is the first max_units units, a long commit is whole, surrogate pairs are one codepoint" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    var long: [max_units + 8]u16 = @splat('a');
    t.compose(g, &long, 1, &r);
    try T.expectEqual(@as(u16, max_units), t.len);
    try T.expectEqual(@as(u16, max_units), t.cursor.start);
    _ = r.take();
    t.commit(g, u("😀\x01"), &r);
    try T.expectEqualStrings("preedit - text 1f600", r.take());
    var lone = [_]u16{ 0xD83D, 'b' };
    t.commit(g, &lone, &r);
    try T.expectEqualStrings("text 62", r.take());
}

test "a composition cut at max_units never ends in half a surrogate pair: what showed is what focus loss commits" {
    // Counts what arrives: the text events, and whether a preedit showed U+FFFD.
    const Count = struct {
        texts: usize = 0,
        replaced: bool = false,
        fn push(c: *@This(), ev: input.InputEvent) void {
            switch (ev) {
                .text => c.texts += 1,
                .preedit => |p| if (std.mem.indexOf(u8, p.text(), "\u{FFFD}") != null) {
                    c.replaced = true;
                },
                else => unreachable,
            }
        }
    };
    var c: Count = .{};
    var t: Text = .{};
    _ = t.setOn(true, &c);
    const g = t.connect(&c);
    var long: [max_units + 1]u16 = @splat('a');
    long[max_units - 1] = 0xD83D; // the pair 😀 straddles the cut
    long[max_units] = 0xDE00;
    t.compose(g, &long, 1, &c);
    try T.expectEqual(@as(u16, max_units - 1), t.len);
    try T.expectEqual(@as(u16, max_units - 1), t.cursor.start);
    try T.expect(!c.replaced);
    try T.expect(t.focusLost(&c));
    try T.expectEqual(@as(usize, max_units - 1), c.texts);
}

test "a new connection discards a composition still showing" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u("ㄱ"), 1, &r);
    const g2 = t.connect(&r);
    try T.expect(g2 != g);
    try T.expectEqualStrings("preedit 3131 3..3 preedit -", r.take());
    t.commit(g, u("x"), &r);
    try T.expectEqualStrings("", r.take());
}

test "text input off discards and silences; nothing speaks while off" {
    var r: Recorder = .{};
    var t, const g = turnedOn(&r);
    t.compose(g, u("나"), 1, &r);
    try T.expect(t.setOn(false, &r));
    try T.expectEqualStrings("preedit b098 3..3 preedit -", r.take());
    try T.expect(!t.setOn(false, &r));
    const g2 = t.connect(&r);
    t.commit(g2, u("x"), &r);
    try T.expectEqualStrings("", r.take());
}

test "a key's character is text while text input is on, on its down and repeats, and not under Control, Meta or the left Alt" {
    var r: Recorder = .{};
    var t: Text = .{};
    const m = keys.meta;
    const down = keys.KeyRecord{ .action = 0, .keycode = 29, .scancode = 30, .meta = 0, .time_ns = 0, .char = 'a' };
    t.key(down, &r);
    try T.expectEqualStrings("", r.take());
    _ = t.setOn(true, &r);
    t.key(down, &r);
    var repeat = down;
    repeat.repeat = 1;
    t.key(repeat, &r);
    var up = down;
    up.action = 1;
    t.key(up, &r);
    var shifted = down;
    shifted.meta = m.shift_on;
    shifted.char = 'A';
    t.key(shifted, &r);
    try T.expectEqualStrings("text 61 text 61 text 41", r.take());
    for ([_]u32{ m.ctrl_on | m.ctrl_left_on, m.meta_on | m.meta_left_on, m.alt_on | m.alt_left_on }) |state| {
        var held = down;
        held.meta = state;
        t.key(held, &r);
    }
    var none = down;
    none.char = 0;
    t.key(none, &r);
    try T.expectEqualStrings("", r.take());
    var altgr = down;
    altgr.meta = m.alt_on | m.alt_right_on;
    altgr.char = 0x20AC;
    t.key(altgr, &r);
    try T.expectEqualStrings("text 20ac", r.take());
}
