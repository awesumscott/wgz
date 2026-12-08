//! Usage tracking, pure and backend-neutral (`docs/design/d3d12-backend.md`, "State tracking and barrier encoding"). The tracker
//! keeps, per buffer and per texture, what used it in `Usage` terms only: the last write, the reads since, and for a texture the
//! backend state of its last scope and that scope's parts. A use that may need synchronisation returns a `Change`, the state before
//! it and the use; whether it needs a barrier, and which, is the backend encoder's to say (`vulkan/sync.zig`).
const std = @import("std");
const Aspect = @import("format.zig").Aspect;

/// Ways a command uses a buffer.
pub const Usage = enum {
    copy_src,
    copy_dst,
    vertex,
    index,
    indirect,
    uniform_vertex,
    uniform_fragment,
    uniform_compute,
    storage_read_vertex,
    storage_read_fragment,
    storage_read_compute,
    storage_write_fragment,
    storage_write_compute,

    /// Whether the use writes the buffer.
    pub fn writes(self: Usage) bool {
        return switch (self) {
            .copy_dst, .storage_write_fragment, .storage_write_compute => true,
            else => false,
        };
    }
};

/// A set of buffer usages.
pub const Usages = std.EnumSet(Usage);

/// A use of a buffer that may need synchronisation: what the buffer held before it, and the use.
pub const BufferChange = struct {
    before: BufferState,
    after: Usage,
};

/// What happened to a buffer so far, as far as synchronisation cares. A buffer is tracked whole.
pub const BufferState = struct {
    /// The last write, null when there is none.
    write: ?Usage = null,
    /// The reads since the last write (all reads when there is none).
    reads: Usages = .empty,

    /// Whether anything used the buffer yet.
    pub fn used(self: BufferState) bool {
        return self.write != null or self.reads.count() != 0;
    }

    /// Records a use of the buffer. Returns the change when the use is a write, or a read the buffer has not held since its last
    /// write (a first use included); null for a read it already held, which nothing needs to order again.
    pub fn use(self: *BufferState, usage: Usage) ?BufferChange {
        const before = self.*;
        if (usage.writes()) {
            self.write = usage;
            self.reads = .empty;
            return .{ .before = before, .after = usage };
        }
        if (self.reads.contains(usage)) return null;
        self.reads.insert(usage);
        return .{ .before = before, .after = usage };
    }
};

// ---------------------------------------------------------------- textures

/// Ways a command uses a texture.
pub const TextureUsage = enum {
    copy_src,
    copy_dst,
    sampled_vertex,
    sampled_fragment,
    sampled_compute,
    storage_read_vertex,
    storage_read_fragment,
    storage_read_compute,
    storage_write_fragment,
    storage_write_compute,
    color_attachment,
    depth_stencil_write,
    depth_stencil_read,
    present,

    /// Whether the use is a sampled binding.
    pub fn isSampled(self: TextureUsage) bool {
        return switch (self) {
            .sampled_vertex, .sampled_fragment, .sampled_compute => true,
            else => false,
        };
    }

    /// Whether the use writes the texture.
    pub fn writes(self: TextureUsage) bool {
        return switch (self) {
            .copy_dst, .storage_write_fragment, .storage_write_compute, .color_attachment, .depth_stencil_write => true,
            else => false,
        };
    }
};

/// A set of texture usages, as one scope (a copy, a render pass) gathers them.
pub const TextureUsages = std.EnumSet(TextureUsage);

/// The parts of a scope that uses a texture as `usages`: the usages themselves when one of them writes and there are others
/// (WebGPU then has them on disjoint subresources, which the texture, tracked whole, cannot hold as one state), else none.
pub fn partsOf(usages: TextureUsages) TextureUsages {
    if (usages.count() < 2) return .empty;
    var it = usages.iterator();
    while (it.next()) |u| if (u.writes()) return usages;
    return .empty;
}

/// Subresources of a texture, in no backend's terms: `mips` levels from `mip`, `layers` array layers from `layer` (a 3D texture's
/// one), of `aspect` (a depth-stencil texture's depth or stencil alone, or every aspect).
pub const Range = struct {
    mip: u32,
    mips: u32 = 1,
    layer: u32,
    layers: u32,
    aspect: Aspect = .all,
};

/// A scope's use of a texture that may need synchronisation: what the texture held before it, the scope's usages, the backend
/// state the scope puts it in, and the scope's parts (`partsOf`) with the subresources its reads are on when the scope named them
/// (`reads_on`: a backend that keeps a state per subresource, D3D12, puts those in the reads' states and the rest in the write's).
pub const TextureChange = struct {
    before: TextureState,
    after: TextureUsages,
    native: u32,
    parts: TextureUsages,
    reads_on: ?Range = null,
};

/// What happened to a texture so far, as far as synchronisation cares. Textures are tracked whole: the backend state of the last
/// scope, the last write, and the reads since (a scope that moves the texture to another state starts the reads over).
pub const TextureState = struct {
    /// Whether anything used the texture yet.
    used: bool = false,
    /// The backend's state for the last scope, opaque here (Vulkan's image layout); 0 is the one a new texture starts in.
    native: u32 = 0,
    /// The last write, null when there is none.
    write: ?TextureUsage = null,
    /// Whether the presentation engine handed the texture over and nothing wrote it since: the first use waits for that.
    acquired: bool = false,
    /// The reads that moved the texture to another state since the last write: later uses wait for them as for the write.
    chained: TextureUsages = .empty,
    /// The reads since the last write or the last move to another state.
    reads: TextureUsages = .empty,
    /// The parts of the last scope (`partsOf`).
    parts: TextureUsages = .empty,
    /// The subresources the reads of the last scope's parts were on, when it named them.
    reads_on: ?Range = null,

    /// The state of a swapchain texture just acquired: used, by the presentation engine, in state 0.
    pub const acquired_from_present: TextureState = .{ .used = true, .acquired = true };

    /// Records a scope that uses the texture as `usages` at once, in the backend state `native`, and returns the change when any of
    /// them may need synchronisation: a write, a move to another state (a first use included), or a read not held since. The
    /// usages of one scope are judged against the state before it, so they do not wait for each other.
    pub fn useScope(self: *TextureState, usages: TextureUsages, native: u32) ?TextureChange {
        return self.useScopeOn(usages, native, null);
    }

    /// `useScope`, for a scope whose reads, when it has parts, are on the subresources `reads` (a copy within one texture: its
    /// source); its writes and the rest of the texture are in `native`.
    pub fn useScopeOn(self: *TextureState, usages: TextureUsages, native: u32, reads: ?Range) ?TextureChange {
        if (usages.count() == 0) return null;
        const before = self.*;
        var any = false;
        var it = usages.iterator();
        while (it.next()) |u| {
            if (!before.used or before.native != native or u.writes() or !before.reads.contains(u)) any = true;
            self.useOne(u, native);
        }
        self.parts = partsOf(usages);
        self.reads_on = if (self.parts.count() != 0) reads else null;
        return if (any) .{ .before = before, .after = usages, .native = native, .parts = self.parts, .reads_on = self.reads_on } else null;
    }

    /// Records one use in `native`: a write starts over, a read that moves the texture to another state starts the reads over and
    /// joins the chain later uses wait for, another read joins the reads.
    fn useOne(self: *TextureState, usage: TextureUsage, native: u32) void {
        const moves = !self.used or self.native != native;
        self.used = true;
        self.native = native;
        if (usage.writes()) {
            self.write = usage;
            self.acquired = false;
            self.chained = .empty;
            self.reads = .empty;
        } else if (moves) {
            self.chained.insert(usage);
            self.reads = .initOne(usage);
        } else self.reads.insert(usage);
    }
};

// ---------------------------------------------------------------- tests

const t = std.testing;

fn bufferChange(s: *BufferState, u: Usage) !BufferChange {
    return s.use(u) orelse error.NoChange;
}

test "the first use of a buffer is a change from nothing, read or write" {
    var a: BufferState = .{};
    try t.expect(!a.used());
    const w = try bufferChange(&a, .copy_dst);
    try t.expectEqual(BufferState{}, w.before);
    try t.expectEqual(Usage.copy_dst, w.after);
    try t.expect(a.used());
    var b: BufferState = .{};
    try t.expectEqual(BufferState{}, (try bufferChange(&b, .vertex)).before);
    try t.expect(b.used());
}

test "a read after a write is a change carrying the write, once per usage" {
    var s: BufferState = .{};
    _ = s.use(.copy_dst);
    const r = try bufferChange(&s, .copy_src);
    try t.expectEqual(@as(?Usage, .copy_dst), r.before.write);
    try t.expect(r.before.reads.count() == 0);
    try t.expectEqual(@as(?BufferChange, null), s.use(.copy_src));
    // another usage of the same stage or access is its own change
    const v = try bufferChange(&s, .uniform_vertex);
    try t.expect(v.before.reads.contains(.copy_src));
    try t.expect((try bufferChange(&s, .uniform_fragment)).before.reads.contains(.uniform_vertex));
    try t.expectEqual(@as(?BufferChange, null), s.use(.uniform_vertex));
}

test "reads of a never-written buffer are changes once each, with no write before them" {
    var s: BufferState = .{};
    try t.expectEqual(@as(?Usage, null), (try bufferChange(&s, .uniform_vertex)).before.write);
    try t.expectEqual(@as(?Usage, null), (try bufferChange(&s, .index)).before.write);
    try t.expectEqual(@as(?BufferChange, null), s.use(.index));
}

test "a write is always a change, carrying the last write and the reads since; it starts the reads over" {
    var s: BufferState = .{};
    _ = s.use(.storage_write_compute);
    _ = s.use(.copy_src);
    _ = s.use(.vertex);
    const w = try bufferChange(&s, .storage_write_compute);
    try t.expectEqual(@as(?Usage, .storage_write_compute), w.before.write);
    try t.expect(w.before.reads.eql(Usages.initMany(&.{ .copy_src, .vertex })));
    const again = try bufferChange(&s, .storage_write_compute);
    try t.expect(again.before.reads.count() == 0);
    const r = try bufferChange(&s, .copy_src);
    try t.expectEqual(@as(?Usage, .storage_write_compute), r.before.write);
}

test "which buffer usages write" {
    for (std.enums.values(Usage)) |u| {
        const expect_write = u == .copy_dst or u == .storage_write_fragment or u == .storage_write_compute;
        try t.expectEqual(expect_write, u.writes());
    }
}

test "which texture usages write, and which are sampled" {
    for (std.enums.values(TextureUsage)) |u| {
        const expect_write = u == .copy_dst or u == .storage_write_fragment or u == .storage_write_compute or u == .color_attachment or u == .depth_stencil_write;
        try t.expectEqual(expect_write, u.writes());
        try t.expectEqual(u == .sampled_vertex or u == .sampled_fragment or u == .sampled_compute, u.isSampled());
    }
}

fn scope(s: *TextureState, usages: []const TextureUsage, native: u32) ?TextureChange {
    return s.useScope(TextureUsages.initMany(usages), native);
}

test "the first use of a texture is a change from the state it starts in" {
    var s: TextureState = .{};
    const c = scope(&s, &.{.copy_dst}, 7).?;
    try t.expectEqual(TextureState{}, c.before);
    try t.expectEqual(@as(u32, 7), c.native);
    try t.expect(c.after.eql(TextureUsages.initOne(.copy_dst)));
    try t.expect(s.used);
    try t.expectEqual(@as(u32, 7), s.native);
    try t.expectEqual(@as(?TextureUsage, .copy_dst), s.write);
    // a first use that only reads moves it too, and starts the chain
    var r: TextureState = .{};
    _ = scope(&r, &.{.sampled_compute}, 0).?;
    try t.expect(r.chained.eql(TextureUsages.initOne(.sampled_compute)));
    try t.expect(r.reads.eql(TextureUsages.initOne(.sampled_compute)));
}

test "reads in one state are changes once per usage; a read in another state moves the texture and starts the reads over" {
    var s: TextureState = .{};
    _ = scope(&s, &.{.copy_dst}, 1);
    const moved = scope(&s, &.{.copy_src}, 2).?;
    try t.expectEqual(@as(u32, 1), moved.before.native);
    try t.expectEqual(@as(?TextureUsage, .copy_dst), moved.before.write);
    try t.expectEqual(@as(?TextureChange, null), scope(&s, &.{.copy_src}, 2));
    const second = scope(&s, &.{.sampled_fragment}, 2).?;
    try t.expect(second.before.reads.eql(TextureUsages.initOne(.copy_src)));
    try t.expectEqual(@as(?TextureChange, null), scope(&s, &.{ .copy_src, .sampled_fragment }, 2));
    // a move back starts over: the chain holds every read that moved it, the reads only the last
    const back = scope(&s, &.{.sampled_fragment}, 3).?;
    try t.expect(back.before.reads.eql(TextureUsages.initMany(&.{ .copy_src, .sampled_fragment })));
    try t.expect(s.chained.eql(TextureUsages.initMany(&.{ .copy_src, .sampled_fragment })));
    try t.expect(s.reads.eql(TextureUsages.initOne(.sampled_fragment)));
    try t.expectEqual(@as(?TextureUsage, .copy_dst), s.write);
}

test "a write is always a change and starts the chain and the reads over" {
    var s: TextureState = .{};
    _ = scope(&s, &.{.color_attachment}, 4);
    try t.expect(scope(&s, &.{.color_attachment}, 4) != null);
    _ = scope(&s, &.{.sampled_fragment}, 5);
    const w = scope(&s, &.{.color_attachment}, 4).?;
    try t.expect(w.before.chained.eql(TextureUsages.initOne(.sampled_fragment)));
    try t.expectEqual(@as(?TextureUsage, .color_attachment), s.write);
    try t.expect(s.chained.count() == 0 and s.reads.count() == 0);
}

test "an acquired texture is used, and the first write forgets the acquire" {
    var s: TextureState = TextureState.acquired_from_present;
    const c = scope(&s, &.{.present}, 9).?;
    try t.expect(c.before.used and c.before.acquired);
    try t.expect(s.acquired);
    _ = scope(&s, &.{.color_attachment}, 4);
    try t.expect(!s.acquired);
}

test "the usages of a scope are judged against the state before it, and recorded in order" {
    var s: TextureState = .{};
    _ = scope(&s, &.{.copy_dst}, 1);
    const c = scope(&s, &.{ .copy_src, .copy_dst }, 2).?;
    try t.expectEqual(@as(?TextureUsage, .copy_dst), c.before.write);
    try t.expect(c.before.reads.count() == 0);
    // copy_src moved it, then copy_dst wrote it: the write wins
    try t.expectEqual(@as(?TextureUsage, .copy_dst), s.write);
    try t.expect(s.chained.count() == 0 and s.reads.count() == 0);
    try t.expectEqual(@as(?TextureChange, null), s.useScope(.empty, 2));
}

test "a mixed scope reports its parts, and the next change carries them as its before" {
    try t.expect(partsOf(TextureUsages.initMany(&.{ .sampled_fragment, .color_attachment })).eql(TextureUsages.initMany(&.{ .sampled_fragment, .color_attachment })));
    try t.expect(partsOf(TextureUsages.initMany(&.{ .copy_src, .copy_dst })).count() == 2);
    try t.expect(partsOf(TextureUsages.initMany(&.{ .sampled_fragment, .storage_read_compute })).count() == 0);
    try t.expect(partsOf(TextureUsages.initOne(.color_attachment)).count() == 0);
    var s: TextureState = .{};
    const mixed = scope(&s, &.{ .sampled_fragment, .color_attachment }, 1).?;
    try t.expect(mixed.parts.eql(TextureUsages.initMany(&.{ .sampled_fragment, .color_attachment })));
    try t.expect(mixed.before.parts.count() == 0);
    const next = scope(&s, &.{.sampled_fragment}, 2).?;
    try t.expect(next.before.parts.eql(mixed.parts));
    try t.expect(next.parts.count() == 0);
    try t.expect(s.parts.count() == 0);
}

test "a mixed scope keeps the subresources its reads are on, and the next change carries them; a scope without parts has none" {
    var s: TextureState = .{};
    const src: Range = .{ .mip = 1, .layer = 2, .layers = 3 };
    const copy = s.useScopeOn(TextureUsages.initMany(&.{ .copy_src, .copy_dst }), 1, src).?;
    try t.expectEqual(src, copy.reads_on.?);
    try t.expectEqual(@as(?Range, null), copy.before.reads_on);
    const next = s.useScopeOn(TextureUsages.initOne(.copy_src), 2, null).?;
    try t.expectEqual(src, next.before.reads_on.?);
    try t.expectEqual(@as(?Range, null), next.reads_on);
    // A range given with no parts names nothing apart.
    try t.expectEqual(@as(?Range, null), s.useScopeOn(TextureUsages.initOne(.copy_dst), 3, src).?.reads_on);
    try t.expectEqual(@as(u32, 1), (Range{ .mip = 0, .layer = 0, .layers = 1 }).mips);
}
