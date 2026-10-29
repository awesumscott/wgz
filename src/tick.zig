//! The idle-gating answer shared by the native frame loop (`frame_loop.Options.on_tick`) and the web host
//! (`web.exportApp` with a frame that returns `TickResult`). Platform-neutral so both sides import it.
const std = @import("std");

/// What a tick decided.
pub const TickResult = enum(u32) {
    /// Draw a frame now (native: acquire, `on_frame`, present; web: the app's frame drew).
    render = 0,
    /// Nothing to draw and nothing to poll: sleep until woken (native: or `Options.idle_ms`; web: until input, a canvas resize, or `web.wake()`).
    idle = 1,
    /// Nothing to draw yet, but the host has work that needs ticking soon (tile decodes, readbacks). Native: sleep `Options.poll_ms`, or until woken.
    /// Web: keep scheduling frames without drawing.
    poll = 2,

    /// The word `wgz_web_frame` returns to the page for this answer.
    pub fn toWord(self: TickResult) u32 {
        return @intFromEnum(self);
    }

    /// The answer for a word returned by `wgz_web_frame`; anything unknown reads as `.render` (keep going).
    pub fn fromWord(word: u32) TickResult {
        return std.enums.fromInt(TickResult, word) orelse .render;
    }
};

test "words round-trip and unknown words keep the loop going" {
    for (std.enums.values(TickResult)) |r| {
        try std.testing.expectEqual(r, TickResult.fromWord(r.toWord()));
    }
    try std.testing.expectEqual(@as(u32, 0), TickResult.render.toWord());
    try std.testing.expectEqual(@as(u32, 1), TickResult.idle.toWord());
    try std.testing.expectEqual(@as(u32, 2), TickResult.poll.toWord());
    try std.testing.expectEqual(TickResult.render, TickResult.fromWord(99));
}
